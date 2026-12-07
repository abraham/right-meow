import Domain
import Foundation
import Storage

// MARK: - Ranking, focus pin & passive-refresh hysteresis

extension WorkspaceCoordinator {
    func loadCachedStateForSWR(
        scope: WorkspaceScope,
        currentUserLogin: String,
        isRefreshing: Bool
    ) async -> AsyncState<FocusQueueState, WorkspaceErrorDisplay> {
        let snapshot = (try? await cacheStore.loadWorkspaceSnapshot(scope: scope)) ?? WorkspaceCacheSnapshot()
        guard !snapshot.items.isEmpty || snapshot.lastUpdated != nil else {
            return .loading(statusMessage: "Fetching issues, PRs, notifications, reviews, and Copilot sessions...")
        }
        return await buildRankedLoadState(
            scope: scope,
            currentUserLogin: currentUserLogin,
            isRefreshing: isRefreshing,
            isFromCache: true,
            trigger: .workspaceSwitch
        )
    }

    func buildRankedLoadState(
        scope: WorkspaceScope,
        currentUserLogin: String,
        isRefreshing: Bool,
        isFromCache: Bool,
        trigger: SyncTrigger
    ) async -> AsyncState<FocusQueueState, WorkspaceErrorDisplay> {
        let timestamp = now()
        let snapshot = (try? await cacheStore.loadWorkspaceSnapshot(scope: scope)) ?? WorkspaceCacheSnapshot()
        let activeSnoozes = (try? await userStateStore.activeSnoozes(scope: scope, now: timestamp)) ?? []
        let prefs = await preferencesStore.load()

        let context = RankingContext(
            currentUserLogin: currentUserLogin,
            scope: scope,
            now: timestamp,
            snoozedIDs: Set(activeSnoozes.map(\.canonicalID)),
            skippedIDs: skippedIDs
        )
        var ranked = prioritizer.rank(items: snapshot.items, context: context, policy: prefs.rankingPolicy)
        ranked = await applyFocusStability(to: ranked, trigger: trigger)

        let queue = FocusQueueState(
            scope: scope,
            rankedTasks: ranked,
            snoozedCount: activeSnoozes.count
        )
        return .success(
            queue,
            metadata: LoadMetadata(
                isRefreshing: isRefreshing,
                partialWarnings: snapshot.partialWarnings,
                lastUpdated: snapshot.lastUpdated ?? timestamp,
                isFromCache: isFromCache
            )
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
