import Domain
import Foundation
import Storage

// MARK: - Ranking, focus pin & passive-refresh hysteresis

extension WorkspaceCoordinator {
    struct RankedWorkspaceLoad: Sendable {
        let loadState: AsyncState<FocusQueueState, WorkspaceErrorDisplay>
        /// Derived from pre-filter cached items so standalone `.queued`/`.inProgress` Copilot sessions
        /// (which Stage 3 drops from `rankedTasks`) still drive `SyncScheduler` fast polling.
        let hasActiveCopilotSession: Bool
    }

    func loadCachedStateForSWR(
        scope: WorkspaceScope,
        currentUserLogin: String,
        isRefreshing: Bool
    ) async -> RankedWorkspaceLoad {
        let snapshot: WorkspaceCacheSnapshot
        do {
            snapshot = try await cacheStore.loadWorkspaceSnapshot(scope: scope)
        } catch {
            return RankedWorkspaceLoad(
                loadState: await cacheReadFailureState(error),
                hasActiveCopilotSession: false
            )
        }
        guard !snapshot.items.isEmpty || snapshot.lastUpdated != nil else {
            return RankedWorkspaceLoad(
                loadState: .loading(
                    statusMessage: "Fetching issues, PRs, notifications, reviews, and Copilot sessions..."),
                hasActiveCopilotSession: false
            )
        }
        return await buildRankedLoadState(
            scope: scope,
            currentUserLogin: currentUserLogin,
            isRefreshing: isRefreshing,
            isFromCache: true,
            trigger: .workspaceSwitch,
            preloadedSnapshot: snapshot
        )
    }

    func buildRankedLoadState(
        scope: WorkspaceScope,
        currentUserLogin: String,
        isRefreshing: Bool,
        isFromCache: Bool,
        trigger: SyncTrigger,
        preloadedSnapshot: WorkspaceCacheSnapshot? = nil
    ) async -> RankedWorkspaceLoad {
        let timestamp = now()
        let snapshot: WorkspaceCacheSnapshot
        let activeSnoozes: [SnoozedTask]
        let expiredSnoozes: [SnoozedTask]
        do {
            if let preloadedSnapshot {
                snapshot = preloadedSnapshot
            } else {
                snapshot = try await cacheStore.loadWorkspaceSnapshot(scope: scope)
            }
            activeSnoozes = try await userStateStore.activeSnoozes(scope: scope, now: timestamp)
            expiredSnoozes = try await userStateStore.recentlyExpiredSnoozes(
                scope: scope,
                within: RankingContext.defaultSnoozeWakeWindow,
                now: timestamp
            )
        } catch {
            let failureState = await cacheReadFailureState(error)
            let preserveCopilotFlag: Bool =
                if case .failure(_, let previous, _) = failureState, previous != nil {
                    hasActiveCopilotSessionInScope
                } else {
                    false
                }
            return RankedWorkspaceLoad(
                loadState: failureState,
                hasActiveCopilotSession: preserveCopilotFlag
            )
        }
        let prefs = await preferencesStore.load()
        let hasActiveCopilot = snapshot.items.contains { Self.isActiveCopilotSession($0, in: scope) }

        let context = RankingContext(
            currentUserLogin: currentUserLogin,
            scope: scope,
            now: timestamp,
            snoozedIDs: Set(activeSnoozes.map(\.canonicalID)),
            skippedIDs: skippedIDs,
            recentlyExpiredSnoozeDates: Dictionary(
                uniqueKeysWithValues: expiredSnoozes.map { ($0.canonicalID, $0.snoozedUntil) })
        )
        var ranked = prioritizer.rank(items: snapshot.items, context: context, policy: prefs.rankingPolicy)
        ranked = await applyFocusStability(to: ranked, trigger: trigger)

        let queue = FocusQueueState(
            scope: scope,
            rankedTasks: ranked,
            snoozedCount: activeSnoozes.count
        )
        let loadState: AsyncState<FocusQueueState, WorkspaceErrorDisplay> = .success(
            queue,
            metadata: LoadMetadata(
                isRefreshing: isRefreshing,
                partialWarnings: snapshot.partialWarnings,
                lastUpdated: snapshot.lastUpdated ?? timestamp,
                isFromCache: isFromCache
            )
        )
        return RankedWorkspaceLoad(loadState: loadState, hasActiveCopilotSession: hasActiveCopilot)
    }

    private static func isActiveCopilotSession(_ item: TaskItem, in scope: WorkspaceScope) -> Bool {
        scope.matches(repoOwner: item.repoOwner)
            && item.isOpen
            && (item.copilotState == .queued || item.copilotState == .inProgress)
    }

    /// A failed cache or snooze read must not render as an empty queue ("all caught up"): keep the last loaded
    /// queue on screen, offer a retry, and log the error.
    private func cacheReadFailureState(_ error: any Error) async -> AsyncState<FocusQueueState, WorkspaceErrorDisplay> {
        let details = SecretRedactor.redact(
            (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription)
        await onActivityEntry(
            ActivityEntry(
                timestamp: now(),
                category: .action,
                summary: "Couldn't read cached tasks",
                endpointOrAction: "Read local task cache",
                outcome: .error,
                redactedDetails: details
            )
        )
        let previous: FocusQueueState? =
            switch state.loadState {
            case .success(let queue, _): queue
            case .failure(_, let previous, _): previous
            case .initial, .loading: nil
            }
        return .failure(
            WorkspaceErrorDisplay(title: "Couldn't read cached tasks", message: details),
            previous: previous,
            retry: RetryDescriptor(label: "Try Again", kind: .refresh)
        )
    }

    private func applyFocusStability(to ranked: [RankedTask], trigger: SyncTrigger) async -> [RankedTask] {
        guard ranked.count > 1,
            case .success(let previousQueue, _) = state.loadState,
            let previousTop = previousQueue.focusedTask,
            let currentIndex = ranked.firstIndex(where: { $0.id == previousTop.id }),
            currentIndex != 0
        else {
            return ranked
        }

        // 1. Hard pin whenever an inline composer / confirmation / in-flight action is active.
        if await isFocusPinned() {
            return pinTask(at: currentIndex, in: ranked)
        }

        // 2. Passive background refresh hysteresis (+12 pt threshold unless contender enters a higher critical tier).
        if trigger == .background {
            let contender = ranked[0]
            let existing = ranked[currentIndex]
            let contenderIsCritical = contender.reasons.contains { $0.severity == .critical }
            let existingIsCritical = existing.reasons.contains { $0.severity == .critical }
            let entersHigherCriticalTier = contenderIsCritical && !existingIsCritical
            if !entersHigherCriticalTier
                && (contender.finalScore - existing.finalScore) < Self.passiveSwitchHysteresisPoints
            {
                return pinTask(at: currentIndex, in: ranked)
            }
        }
        return ranked
    }

    private func pinTask(at index: Int, in list: [RankedTask]) -> [RankedTask] {
        var reordered = list
        let pinned = reordered.remove(at: index)
        reordered.insert(pinned, at: 0)
        return reordered
    }
}
