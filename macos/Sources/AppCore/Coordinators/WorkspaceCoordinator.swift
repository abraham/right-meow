package import Domain
package import Foundation
package import GitHubAPI
package import Storage

package enum SyncTrigger: Equatable, Sendable {
    case workspaceSwitch
    case manual
    case background
    case postAction
}

/// Coordinates SWR workspace reads, concurrent isolated GitHub source syncs, ghost-task cleanup,
/// epoch cancellation, focus-pin & hysteresis stability, and lazy focused-#1 enrichment.
package actor WorkspaceCoordinator {
    package typealias NowFunction = @Sendable () -> Date
    package typealias Observer = @Sendable (WorkspaceCoreState) async -> Void

    let syncClient: any GitHubSyncProviding
    let cacheStore: any GitHubCacheStore
    let validatorStore: any HTTPValidatorStore
    let userStateStore: any UserStateStore
    let preferencesStore: any PreferencesStore
    let prioritizer: any TaskPrioritizing
    let hydrationPolicy: HydrationPolicy
    var isFocusPinned: @Sendable () async -> Bool
    /// PRs with a connected Event Stream (their events refresh volatile fields, so polling relaxes).
    var streamedTaskIDs: @Sendable () async -> Set<TaskCanonicalID> = { [] }
    let onUnauthorized: @Sendable (AuthFailureReason) async -> Void
    let onActivityEntry: @Sendable (ActivityEntry) async -> Void
    let now: NowFunction
    var observer: Observer

    var state = WorkspaceCoreState()
    var hasActiveCopilotSessionInScope = false
    var lastRecordedTopTaskID: TaskCanonicalID?
    var currentUserLogin: String?
    var skippedIDs: Set<TaskCanonicalID> = []
    var epoch: UInt64 = 0
    var consecutiveSyncFailures: Int = 0
    var sourceFailureCounts: [String: Int] = [:]
    private var syncTask: Task<Void, Never>?
    var enrichmentTask: Task<Void, Never>?
    var focusedPRDetails: FocusedPRDetails?
    var focusedTaskDetail: FocusedTaskDetailCore?
    var focusedDetailTaskID: TaskCanonicalID?
    var avatarDataCache: [URL: Data] = [:]
    /// Nodes found by the latest discovery in `plannedWorkScope`, with the slices that pick their hydration fields.
    var plannedWorkNodes: [TaskCanonicalID: PlannedWorkNode] = [:]
    var plannedWorkScope: WorkspaceScope?
    /// Epoch of the full sync in progress, so a volatile-only refresh never overlaps one.
    var syncInFlightEpoch: UInt64?

    package init(
        syncClient: any GitHubSyncProviding,
        cacheStore: any GitHubCacheStore,
        validatorStore: any HTTPValidatorStore,
        userStateStore: any UserStateStore,
        preferencesStore: any PreferencesStore,
        prioritizer: any TaskPrioritizing = RuleBasedPrioritizer(),
        hydrationPolicy: HydrationPolicy = .default,
        isFocusPinned: @escaping @Sendable () async -> Bool = { false },
        onUnauthorized: @escaping @Sendable (AuthFailureReason) async -> Void = { _ in },
        onActivityEntry: @escaping @Sendable (ActivityEntry) async -> Void = { _ in },
        now: @escaping NowFunction = Date.init,
        observer: @escaping Observer = { _ in }
    ) {
        self.syncClient = syncClient
        self.cacheStore = cacheStore
        self.validatorStore = validatorStore
        self.userStateStore = userStateStore
        self.preferencesStore = preferencesStore
        self.prioritizer = prioritizer
        self.hydrationPolicy = hydrationPolicy
        self.isFocusPinned = isFocusPinned
        self.onUnauthorized = onUnauthorized
        self.onActivityEntry = onActivityEntry
        self.now = now
        self.observer = observer
    }

    package func setObserver(_ observer: @escaping Observer) {
        self.observer = observer
    }

    package func setFocusPinProvider(_ provider: @escaping @Sendable () async -> Bool) {
        self.isFocusPinned = provider
    }

    package func currentState() -> WorkspaceCoreState {
        assertNotMainThread()
        return state
    }

    package func currentFocusedPRDetails() -> FocusedPRDetails? {
        assertNotMainThread()
        return focusedPRDetails
    }

    package func waitForActiveSync() async {
        await syncTask?.value
    }

    package func cancelAllWork() {
        assertNotMainThread()
        epoch &+= 1
        syncTask?.cancel()
        syncTask = nil
        enrichmentTask?.cancel()
        enrichmentTask = nil
    }

    package func resetForSignOutOrAccountSwitch() async {
        assertNotMainThread()
        cancelAllWork()
        currentUserLogin = nil
        skippedIDs.removeAll()
        hasActiveCopilotSessionInScope = false
        consecutiveSyncFailures = 0
        sourceFailureCounts.removeAll()
        lastRecordedTopTaskID = nil
        focusedPRDetails = nil
        focusedTaskDetail = nil
        focusedDetailTaskID = nil
        avatarDataCache.removeAll()
        plannedWorkNodes.removeAll()
        plannedWorkScope = nil
        state = WorkspaceCoreState()
        await observer(state)
    }

    package func updateWorkspaces(_ workspaces: [WorkspaceSummary]) async {
        assertNotMainThread()
        state = WorkspaceCoreState(
            activeScope: state.activeScope,
            workspaces: workspaces,
            loadState: state.loadState,
            focusedDetail: currentFocusedDetail(for: state.loadState)
        )
        await observer(state)
    }

    /// Updates a workspace's persisted and in-memory `ssoStatus` (e.g. when a sync or mutation hits `403 X-GitHub-SSO`).
    package func updateWorkspaceSSOStatus(_ status: WorkspaceSSOStatus, for scope: WorkspaceScope) async {
        assertNotMainThread()
        try? await cacheStore.updateWorkspaceSSOStatus(scope: scope, status: status)
        let updatedWorkspaces = Self.workspacesWithSSOStatus(state.workspaces, status: status, for: scope)
        guard updatedWorkspaces != state.workspaces else { return }
        state = WorkspaceCoreState(
            activeScope: state.activeScope,
            workspaces: updatedWorkspaces,
            loadState: state.loadState,
            focusedDetail: currentFocusedDetail(for: state.loadState)
        )
        await observer(state)
    }

    static func workspacesWithSSOStatus(
        _ workspaces: [WorkspaceSummary],
        status: WorkspaceSSOStatus,
        for scope: WorkspaceScope
    ) -> [WorkspaceSummary] {
        workspaces.map { ws in
            guard ws.scope == scope, ws.ssoStatus != status else { return ws }
            return WorkspaceSummary(
                scope: ws.scope,
                displayName: ws.displayName,
                queuedCount: ws.queuedCount,
                ssoStatus: status
            )
        }
    }

    package func selectWorkspace(
        _ scope: WorkspaceScope,
        currentUserLogin: String,
        workspaces: [WorkspaceSummary]? = nil,
        trigger: SyncTrigger = .workspaceSwitch
    ) async {
        assertNotMainThread()
        self.currentUserLogin = currentUserLogin
        epoch &+= 1
        let capturedEpoch = epoch
        syncTask?.cancel()
        enrichmentTask?.cancel()
        hasActiveCopilotSessionInScope = false
        consecutiveSyncFailures = 0
        lastRecordedTopTaskID = nil
        focusedPRDetails = nil
        focusedTaskDetail = nil
        focusedDetailTaskID = nil
        if plannedWorkScope != scope {
            plannedWorkNodes.removeAll()
            plannedWorkScope = nil
        }

        _ = await preferencesStore.update { $0.lastWorkspaceScope = scope }
        let resolvedWorkspaces =
            workspaces ?? (state.workspaces.isEmpty ? [WorkspaceSummary(scope: scope)] : state.workspaces)

        // 1. Immediate SWR read from local SQLite cache (< 10 ms).
        let cached = await loadCachedStateForSWR(
            scope: scope,
            currentUserLogin: currentUserLogin,
            isRefreshing: true
        )
        hasActiveCopilotSessionInScope = cached.hasActiveCopilotSession
        state = WorkspaceCoreState(
            activeScope: scope,
            workspaces: resolvedWorkspaces,
            loadState: cached.loadState,
            focusedDetail: nil
        )
        await recordShownAsTopIfChanged(for: cached.loadState)
        await observer(state)

        // 2. Launch concurrent live revalidation in the background for this epoch.
        syncTask = Task { [weak self] in
            await self?.performSync(
                capturedEpoch: capturedEpoch,
                scope: scope,
                currentUserLogin: currentUserLogin,
                trigger: trigger
            )
        }
    }

    package func refresh(trigger: SyncTrigger) async {
        assertNotMainThread()
        guard let scope = state.activeScope, let login = currentUserLogin else { return }

        epoch &+= 1
        let capturedEpoch = epoch
        syncTask?.cancel()

        // Show non-blocking refreshing indicator while keeping any loaded content visible.
        if case .success(let queue, let meta) = state.loadState {
            state = WorkspaceCoreState(
                activeScope: scope,
                workspaces: state.workspaces,
                loadState: .success(
                    queue,
                    metadata: LoadMetadata(
                        isRefreshing: true,
                        partialWarnings: meta.partialWarnings,
                        lastUpdated: meta.lastUpdated,
                        isFromCache: meta.isFromCache
                    )
                ),
                focusedDetail: currentFocusedDetail(for: state.loadState)
            )
            await observer(state)
        } else if case .initial = state.loadState {
            state = WorkspaceCoreState(
                activeScope: scope,
                workspaces: state.workspaces,
                loadState: .loading(statusMessage: "Syncing \(scope.displayTitle)..."),
                focusedDetail: nil
            )
            await observer(state)
        }

        syncTask = Task { [weak self] in
            await self?.performSync(
                capturedEpoch: capturedEpoch,
                scope: scope,
                currentUserLogin: login,
                trigger: trigger
            )
        }
    }

    package func skipFocusedTask() async {
        assertNotMainThread()
        if case .success(let queue, _) = state.loadState, let focused = queue.focusedTask {
            skippedIDs.insert(focused.item.canonicalID)
            if let signal = focused.primarySignalID {
                try? await userStateStore.recordRankingDiagnostic(
                    signalID: signal.rawValue, event: .skipped, now: now())
            }
            await rerankLocally(trigger: .postAction)
        }
    }

    package func unskipAllTasks() async {
        assertNotMainThread()
        guard !skippedIDs.isEmpty else { return }
        skippedIDs.removeAll()
        await rerankLocally(trigger: .postAction)
    }

    func recordShownAsTopIfChanged(for loadState: AsyncState<FocusQueueState, WorkspaceErrorDisplay>) async {
        guard case .success(let queue, _) = loadState else { return }
        guard let focused = queue.focusedTask else {
            lastRecordedTopTaskID = nil
            return
        }
        guard focused.id != lastRecordedTopTaskID else { return }
        lastRecordedTopTaskID = focused.id
        if let signal = focused.primarySignalID {
            try? await userStateStore.recordRankingDiagnostic(
                signalID: signal.rawValue, event: .shownAsTop, now: now())
        }
    }

    /// Re-ranks immediately from local SQLite cache + current snoozes/skips (zero network calls).
    package func rerankLocally(trigger: SyncTrigger = .postAction) async {
        assertNotMainThread()
        guard let scope = state.activeScope, let login = currentUserLogin else { return }
        let existingRefreshing: Bool
        if case .success(_, let meta) = state.loadState {
            existingRefreshing = meta.isRefreshing
        } else {
            existingRefreshing = false
        }

        let updated = await buildRankedLoadState(
            scope: scope,
            currentUserLogin: login,
            isRefreshing: existingRefreshing,
            isFromCache: true,
            trigger: trigger
        )
        hasActiveCopilotSessionInScope = updated.hasActiveCopilotSession
        state = WorkspaceCoreState(
            activeScope: scope,
            workspaces: state.workspaces,
            loadState: updated.loadState,
            focusedDetail: currentFocusedDetail(for: updated.loadState)
        )
        await recordShownAsTopIfChanged(for: updated.loadState)
        await observer(state)
        scheduleFocusedEnrichmentIfNeeded(for: state.loadState, expectedEpoch: epoch)
    }

    package func hasActiveCopilotSession() async -> Bool {
        assertNotMainThread()
        return hasActiveCopilotSessionInScope
    }

    package func earliestSnoozeWakeDate() async -> Date? {
        assertNotMainThread()
        guard let scope = state.activeScope else { return nil }
        let snoozes = (try? await userStateStore.activeSnoozes(scope: scope, now: now())) ?? []
        return snoozes.map(\.snoozedUntil).min()
    }

    package func consecutiveSyncFailuresCount() async -> Int {
        assertNotMainThread()
        return consecutiveSyncFailures
    }

    /// Returns the earliest retry date when every primary source in the active workspace is in cooldown,
    /// allowing `SyncScheduler` to defer background wakes until at least one source is eligible again.
    package func nextEligibleBackgroundRefreshDate() async -> Date? {
        assertNotMainThread()
        guard let scope = state.activeScope else { return nil }
        let retryDates = (try? await cacheStore.sourceNextRetryDates(scope: scope)) ?? [:]
        let current = now()
        var activeDates: [Date] = []
        for sourceKind in Self.primarySyncSources {
            guard let retryAt = retryDates[sourceKind], retryAt > current else {
                return nil
            }
            activeDates.append(retryAt)
        }
        return activeDates.min()
    }

    /// Clears transient network/server sync backoff after connectivity returns while preserving rate-limit cooldowns.
    package func resetTransientSyncBackoff() async {
        assertNotMainThread()
        consecutiveSyncFailures = 0
        sourceFailureCounts.removeAll()
        if let scope = state.activeScope {
            try? await cacheStore.clearTransientSourceRetries(scope: scope)
        }
    }
}
