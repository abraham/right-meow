public import Foundation
public import Domain
public import GitHubAPI
public import Storage

public enum SyncTrigger: Equatable, Sendable {
    case workspaceSwitch
    case manual
    case background
    case postAction
}

/// Coordinates SWR workspace reads, concurrent isolated GitHub source syncs, ghost-task cleanup,
/// epoch cancellation, focus-pin & hysteresis stability, and lazy focused-#1 enrichment.
public actor WorkspaceCoordinator {
    public typealias NowFunction = @Sendable () -> Date
    public typealias Observer = @Sendable (WorkspaceCoreState) async -> Void

    private static let passiveSwitchHysteresisPoints: Double = 12.0

    private let syncClient: any GitHubSyncProviding
    private let cacheStore: any GitHubCacheStore
    private let validatorStore: any HTTPValidatorStore
    private let userStateStore: any UserStateStore
    private let preferencesStore: any PreferencesStore
    private let prioritizer: any TaskPrioritizing
    private var isFocusPinned: @Sendable () async -> Bool
    private let onUnauthorized: @Sendable (AuthFailureReason) async -> Void
    private let onActivityEntry: @Sendable (ActivityEntry) async -> Void
    private let now: NowFunction
    private var observer: Observer

    private var state = WorkspaceCoreState()
    private var currentUserLogin: String?
    private var skippedIDs: Set<TaskCanonicalID> = []
    private var epoch: UInt64 = 0
    private var syncTask: Task<Void, Never>?
    private var enrichmentTask: Task<Void, Never>?
    private var focusedPRDetails: FocusedPRDetails?
    private var focusedDetailTaskID: TaskCanonicalID?

    public init(
        syncClient: any GitHubSyncProviding,
        cacheStore: any GitHubCacheStore,
        validatorStore: any HTTPValidatorStore,
        userStateStore: any UserStateStore,
        preferencesStore: any PreferencesStore,
        prioritizer: any TaskPrioritizing = RuleBasedPrioritizer(),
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
        self.isFocusPinned = isFocusPinned
        self.onUnauthorized = onUnauthorized
        self.onActivityEntry = onActivityEntry
        self.now = now
        self.observer = observer
    }

    public func setObserver(_ observer: @escaping Observer) {
        self.observer = observer
    }

    public func setFocusPinProvider(_ provider: @escaping @Sendable () async -> Bool) {
        self.isFocusPinned = provider
    }

    public func currentState() -> WorkspaceCoreState {
        assertNotMainThread()
        return state
    }

    public func currentFocusedPRDetails() -> FocusedPRDetails? {
        assertNotMainThread()
        return focusedPRDetails
    }

    public func waitForActiveSync() async {
        await syncTask?.value
    }

    public func cancelAllWork() {
        assertNotMainThread()
        epoch &+= 1
        syncTask?.cancel()
        syncTask = nil
        enrichmentTask?.cancel()
        enrichmentTask = nil
    }

    public func resetForSignOutOrAccountSwitch() async {
        assertNotMainThread()
        cancelAllWork()
        currentUserLogin = nil
        skippedIDs.removeAll()
        focusedPRDetails = nil
        focusedDetailTaskID = nil
        state = WorkspaceCoreState()
        await observer(state)
    }

    public func updateWorkspaces(_ workspaces: [WorkspaceSummary]) async {
        assertNotMainThread()
        state = WorkspaceCoreState(
            activeScope: state.activeScope,
            workspaces: workspaces,
            loadState: state.loadState,
            focusedDetail: currentFocusedDetail(for: state.loadState)
        )
        await observer(state)
    }

    public func selectWorkspace(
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
        focusedPRDetails = nil
        focusedDetailTaskID = nil

        _ = await preferencesStore.update { $0.lastWorkspaceScope = scope }
        let resolvedWorkspaces = workspaces ?? (state.workspaces.isEmpty ? [WorkspaceSummary(scope: scope)] : state.workspaces)

        // 1. Immediate SWR read from local SQLite cache (< 10 ms).
        let cachedLoadState = await loadCachedStateForSWR(
            scope: scope,
            currentUserLogin: currentUserLogin,
            isRefreshing: true
        )
        state = WorkspaceCoreState(
            activeScope: scope,
            workspaces: resolvedWorkspaces,
            loadState: cachedLoadState,
            focusedDetail: nil
        )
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

    public func refresh(trigger: SyncTrigger) async {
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

    public func skipFocusedTask() async {
        assertNotMainThread()
        if case .success(let queue, _) = state.loadState, let focused = queue.focusedTask {
            skippedIDs.insert(focused.item.canonicalID)
            await rerankLocally(trigger: .postAction)
        }
    }

    /// Re-ranks immediately from local SQLite cache + current snoozes/skips (zero network calls).
    public func rerankLocally(trigger: SyncTrigger = .postAction) async {
        assertNotMainThread()
        guard let scope = state.activeScope, let login = currentUserLogin else { return }
        let existingRefreshing: Bool
        if case .success(_, let meta) = state.loadState {
            existingRefreshing = meta.isRefreshing
        } else {
            existingRefreshing = false
        }

        let newLoadState = await buildRankedLoadState(
            scope: scope,
            currentUserLogin: login,
            isRefreshing: existingRefreshing,
            isFromCache: true,
            trigger: trigger
        )
        state = WorkspaceCoreState(
            activeScope: scope,
            workspaces: state.workspaces,
            loadState: newLoadState,
            focusedDetail: currentFocusedDetail(for: newLoadState)
        )
        await observer(state)
        scheduleFocusedEnrichmentIfNeeded(for: state.loadState, expectedEpoch: epoch)
    }

    public func hasActiveCopilotSession() async -> Bool {
        assertNotMainThread()
        guard case .success(let queue, _) = state.loadState else { return false }
        return queue.rankedTasks.contains {
            $0.item.copilotState == .queued || $0.item.copilotState == .inProgress
        }
    }

    public func earliestSnoozeWakeDate() async -> Date? {
        assertNotMainThread()
        guard let scope = state.activeScope else { return nil }
        let snoozes = (try? await userStateStore.activeSnoozes(scope: scope, now: now())) ?? []
        return snoozes.map(\.snoozedUntil).min()
    }

    // MARK: - Concurrent Source Sync

    private enum SourceSyncOutcome: Sendable {
        case succeeded
        case notModified
        case skippedFresh
        case failed(GitHubAPIError)
    }

    private func performSync(
        capturedEpoch: UInt64,
        scope: WorkspaceScope,
        currentUserLogin: String,
        trigger: SyncTrigger
    ) async {
        assertNotMainThread()

        let outcomes = await withTaskGroup(of: SourceSyncOutcome.self) { group -> [SourceSyncOutcome] in
            group.addTask { [weak self] in
                guard let self else { return .skippedFresh }
                return await self.syncGraphQLWork(scope: scope, currentUserLogin: currentUserLogin)
            }
            group.addTask { [weak self] in
                guard let self else { return .skippedFresh }
                return await self.syncNotifications(scope: scope, currentUserLogin: currentUserLogin, trigger: trigger)
            }
            group.addTask { [weak self] in
                guard let self else { return .skippedFresh }
                return await self.syncCopilotTasks(scope: scope, currentUserLogin: currentUserLogin, trigger: trigger)
            }

            var results: [SourceSyncOutcome] = []
            for await outcome in group {
                results.append(outcome)
            }
            return results
        }

        guard capturedEpoch == epoch, !Task.isCancelled else { return }

        // Check if any source signaled 401 unauthorized.
        var fatalFailures: [GitHubAPIError] = []
        var anyHealthy = false
        for outcome in outcomes {
            switch outcome {
            case .succeeded, .notModified, .skippedFresh:
                anyHealthy = true
            case .failed(let error):
                if case .unauthorized = error {
                    await onUnauthorized(.tokenExpiredOrRevoked)
                }
                fatalFailures.append(error)
            }
        }

        let snapshot = (try? await cacheStore.loadWorkspaceSnapshot(scope: scope)) ?? WorkspaceCacheSnapshot()
        if !anyHealthy && snapshot.items.isEmpty, let primaryError = fatalFailures.first {
            let (display, retry) = Self.mapFatalFailure(primaryError)
            state = WorkspaceCoreState(
                activeScope: scope,
                workspaces: state.workspaces,
                loadState: .failure(display, previous: nil, retry: retry)
            )
            await observer(state)
            return
        }

        let updatedLoadState = await buildRankedLoadState(
            scope: scope,
            currentUserLogin: currentUserLogin,
            isRefreshing: false,
            isFromCache: false,
            trigger: trigger
        )

        guard capturedEpoch == epoch, !Task.isCancelled else { return }
        state = WorkspaceCoreState(
            activeScope: scope,
            workspaces: state.workspaces,
            loadState: updatedLoadState,
            focusedDetail: currentFocusedDetail(for: updatedLoadState)
        )
        await observer(state)
        scheduleFocusedEnrichmentIfNeeded(for: updatedLoadState, expectedEpoch: capturedEpoch)
    }

    private func syncGraphQLWork(scope: WorkspaceScope, currentUserLogin: String) async -> SourceSyncOutcome {
        do {
            let batch = try await syncClient.fetchWorkspaceWork(scope: scope, currentUserLogin: currentUserLogin)
            let timestamp = now()
            let slices: [(kind: String, items: [TaskItem])] = [
                ("authored_pr", batch.authoredPRs),
                ("assigned_pr", batch.assignedPRs),
                ("review_requested", batch.reviewRequestedPRs),
                ("assigned_issue", batch.assignedIssues),
                ("mention", batch.mentionedItems),
            ]
            for slice in slices {
                let truncated = batch.isTruncatedBySource[slice.kind] ?? false
                try await cacheStore.applySourceSync(
                    accountLogin: currentUserLogin,
                    scope: scope,
                    sourceKind: slice.kind,
                    items: slice.items,
                    syncMeta: SourceSyncMetadata(
                        status: .ok,
                        attemptedAt: timestamp,
                        succeededAt: timestamp,
                        httpStatus: 200,
                        pagesFetched: 1,
                        isTruncated: truncated
                    )
                )
            }
            if let partial = batch.partialErrors.first {
                let (status, httpCode, msg, retryAt) = Self.describeFailure(partial, sourceName: "GraphQL work")
                try? await cacheStore.recordSourceFailure(
                    scope: scope,
                    sourceKind: "graphql_partial",
                    status: status,
                    httpStatus: httpCode,
                    message: msg,
                    nextRetryAt: retryAt,
                    at: timestamp
                )
                await recordSyncFailureActivity(
                    endpoint: "GraphQL WorkspaceWorkQuery",
                    status: status,
                    httpStatus: httpCode,
                    summary: msg,
                    error: partial,
                    at: timestamp
                )
            }
            return .succeeded
        } catch is CancellationError {
            return .skippedFresh
        } catch let error as GitHubAPIError {
            let timestamp = now()
            let (status, httpCode, msg, retryAt) = Self.describeFailure(error, sourceName: "GitHub work")
            try? await cacheStore.recordSourceFailure(
                scope: scope,
                sourceKind: "graphql_work",
                status: status,
                httpStatus: httpCode,
                message: msg,
                nextRetryAt: retryAt,
                at: timestamp
            )
            if Self.requiresExplicitSyncActivityEntry(error) {
                await recordSyncFailureActivity(
                    endpoint: "GraphQL WorkspaceWorkQuery",
                    status: status,
                    httpStatus: httpCode,
                    summary: msg,
                    error: error,
                    at: timestamp
                )
            }
            return .failed(error)
        } catch {
            let timestamp = now()
            let wrapped = GitHubAPIError.network(code: -1, message: error.localizedDescription)
            try? await cacheStore.recordSourceFailure(
                scope: scope,
                sourceKind: "graphql_work",
                status: .error,
                httpStatus: nil,
                message: error.localizedDescription,
                nextRetryAt: nil,
                at: timestamp
            )
            await recordSyncFailureActivity(
                endpoint: "GraphQL WorkspaceWorkQuery",
                status: .error,
                httpStatus: nil,
                summary: "GitHub work failed to sync",
                error: error,
                at: timestamp
            )
            return .failed(wrapped)
        }
    }

    private func syncNotifications(
        scope: WorkspaceScope,
        currentUserLogin: String,
        trigger: SyncTrigger
    ) async -> SourceSyncOutcome {
        let cacheKey = "global|notifications"
        let storedRecord = try? await validatorStore.validator(for: cacheKey)
        if trigger == .background, let storedRecord, now() < storedRecord.nextEligibleAt {
            return .skippedFresh
        }

        let apiValidator = storedRecord.map {
            HTTPValidator(
                cacheKey: $0.cacheKey,
                etag: $0.etag,
                lastModified: $0.lastModified,
                pollIntervalSeconds: $0.pollIntervalSeconds,
                fetchedAt: $0.fetchedAt,
                nextEligibleAt: $0.nextEligibleAt
            )
        }

        do {
            let response = try await syncClient.fetchNotifications(validator: apiValidator)
            let timestamp = now()
            switch response {
            case .notModified:
                try? await cacheStore.recordSourceNotModified(scope: scope, sourceKind: "notifications", at: timestamp)
                if let storedRecord {
                    let poll = TimeInterval(max(storedRecord.pollIntervalSeconds ?? 60, 60))
                    try? await validatorStore.upsert(
                        HTTPValidatorRecord(
                            cacheKey: storedRecord.cacheKey,
                            scopeKey: storedRecord.scopeKey,
                            sourceKind: storedRecord.sourceKind,
                            requestFingerprint: storedRecord.requestFingerprint,
                            etag: storedRecord.etag,
                            lastModified: storedRecord.lastModified,
                            pollIntervalSeconds: storedRecord.pollIntervalSeconds,
                            fetchedAt: timestamp,
                            nextEligibleAt: timestamp.addingTimeInterval(poll)
                        )
                    )
                }
                return .notModified

            case .modified(let page, let newValidator):
                let scopedItems = page.items.filter { scope.matches(repoOwner: $0.repoOwner) }
                try await cacheStore.applySourceSync(
                    accountLogin: currentUserLogin,
                    scope: scope,
                    sourceKind: "notifications",
                    items: scopedItems,
                    syncMeta: SourceSyncMetadata(
                        status: .ok,
                        attemptedAt: timestamp,
                        succeededAt: timestamp,
                        httpStatus: 200,
                        pagesFetched: page.pagesFetched,
                        isTruncated: page.isTruncated
                    )
                )
                if let newValidator {
                    try? await validatorStore.upsert(
                        HTTPValidatorRecord(
                            cacheKey: cacheKey,
                            scopeKey: "global",
                            sourceKind: "notifications",
                            requestFingerprint: "GET /notifications",
                            etag: newValidator.etag,
                            lastModified: newValidator.lastModified,
                            pollIntervalSeconds: newValidator.pollIntervalSeconds,
                            fetchedAt: newValidator.fetchedAt,
                            nextEligibleAt: newValidator.nextEligibleAt
                        )
                    )
                }
                return .succeeded
            }
        } catch is CancellationError {
            return .skippedFresh
        } catch let error as GitHubAPIError {
            let timestamp = now()
            let (status, httpCode, msg, retryAt) = Self.describeFailure(error, sourceName: "Notifications")
            try? await cacheStore.recordSourceFailure(
                scope: scope,
                sourceKind: "notifications",
                status: status,
                httpStatus: httpCode,
                message: msg,
                nextRetryAt: retryAt,
                at: timestamp
            )
            if Self.requiresExplicitSyncActivityEntry(error) {
                await recordSyncFailureActivity(
                    endpoint: "GET /notifications",
                    status: status,
                    httpStatus: httpCode,
                    summary: msg,
                    error: error,
                    at: timestamp
                )
            }
            return .failed(error)
        } catch {
            let timestamp = now()
            let wrapped = GitHubAPIError.network(code: -1, message: error.localizedDescription)
            try? await cacheStore.recordSourceFailure(
                scope: scope,
                sourceKind: "notifications",
                status: .error,
                httpStatus: nil,
                message: error.localizedDescription,
                nextRetryAt: nil,
                at: timestamp
            )
            await recordSyncFailureActivity(
                endpoint: "GET /notifications",
                status: .error,
                httpStatus: nil,
                summary: "Notifications failed to sync",
                error: error,
                at: timestamp
            )
            return .failed(wrapped)
        }
    }

    private func syncCopilotTasks(
        scope: WorkspaceScope,
        currentUserLogin: String,
        trigger: SyncTrigger
    ) async -> SourceSyncOutcome {
        let cacheKey = "\(scope.scopeKey)|copilot_tasks"
        let storedRecord = try? await validatorStore.validator(for: cacheKey)
        if trigger == .background, let storedRecord, now() < storedRecord.nextEligibleAt {
            return .skippedFresh
        }

        let apiValidator = storedRecord.map {
            HTTPValidator(
                cacheKey: $0.cacheKey,
                etag: $0.etag,
                lastModified: $0.lastModified,
                pollIntervalSeconds: $0.pollIntervalSeconds,
                fetchedAt: $0.fetchedAt,
                nextEligibleAt: $0.nextEligibleAt
            )
        }

        do {
            let response = try await syncClient.fetchCopilotTasks(scope: scope, validator: apiValidator)
            let timestamp = now()
            switch response {
            case .notModified:
                try? await cacheStore.recordSourceNotModified(scope: scope, sourceKind: "copilot_tasks", at: timestamp)
                return .notModified

            case .modified(let page, let newValidator):
                try await cacheStore.applySourceSync(
                    accountLogin: currentUserLogin,
                    scope: scope,
                    sourceKind: "copilot_tasks",
                    items: page.items,
                    syncMeta: SourceSyncMetadata(
                        status: .ok,
                        attemptedAt: timestamp,
                        succeededAt: timestamp,
                        httpStatus: 200,
                        pagesFetched: page.pagesFetched,
                        isTruncated: page.isTruncated
                    )
                )
                if let newValidator {
                    try? await validatorStore.upsert(
                        HTTPValidatorRecord(
                            cacheKey: cacheKey,
                            scopeKey: scope.scopeKey,
                            sourceKind: "copilot_tasks",
                            requestFingerprint: "GET /agents/tasks",
                            etag: newValidator.etag,
                            lastModified: newValidator.lastModified,
                            pollIntervalSeconds: newValidator.pollIntervalSeconds,
                            fetchedAt: newValidator.fetchedAt,
                            nextEligibleAt: newValidator.nextEligibleAt
                        )
                    )
                }
                return .succeeded
            }
        } catch is CancellationError {
            return .skippedFresh
        } catch let error as GitHubAPIError {
            let timestamp = now()
            let (status, httpCode, msg, retryAt) = Self.describeFailure(error, sourceName: "Copilot tasks")
            try? await cacheStore.recordSourceFailure(
                scope: scope,
                sourceKind: "copilot_tasks",
                status: status,
                httpStatus: httpCode,
                message: msg,
                nextRetryAt: retryAt,
                at: timestamp
            )
            if Self.requiresExplicitSyncActivityEntry(error) {
                await recordSyncFailureActivity(
                    endpoint: "GET /agents/tasks",
                    status: status,
                    httpStatus: httpCode,
                    summary: msg,
                    error: error,
                    at: timestamp
                )
            }
            return .failed(error)
        } catch {
            let timestamp = now()
            let wrapped = GitHubAPIError.network(code: -1, message: error.localizedDescription)
            try? await cacheStore.recordSourceFailure(
                scope: scope,
                sourceKind: "copilot_tasks",
                status: .error,
                httpStatus: nil,
                message: error.localizedDescription,
                nextRetryAt: nil,
                at: timestamp
            )
            await recordSyncFailureActivity(
                endpoint: "GET /agents/tasks",
                status: .error,
                httpStatus: nil,
                summary: "Copilot tasks failed to sync",
                error: error,
                at: timestamp
            )
            return .failed(wrapped)
        }
    }

    // MARK: - Ranking, Focus Pin & Hysteresis

    private func loadCachedStateForSWR(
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

    private func buildRankedLoadState(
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
            if !entersHigherCriticalTier && (contender.finalScore - existing.finalScore) < Self.passiveSwitchHysteresisPoints {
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

    // MARK: - Lazy Focused-#1 Enrichment

    private func currentFocusedDetail(
        for loadState: AsyncState<FocusQueueState, WorkspaceErrorDisplay>
    ) -> FocusedTaskDetailCore? {
        guard case .success(let queue, _) = loadState,
              let focused = queue.focusedTask,
              let detailTaskID = focusedDetailTaskID,
              detailTaskID == focused.item.canonicalID,
              let details = focusedPRDetails
        else {
            return nil
        }
        let latestComment = details.recentComments.last(where: { !$0.isAuthorBot }) ?? details.recentComments.last
        return FocusedTaskDetailCore(
            taskID: detailTaskID,
            headRefName: details.headRefName,
            baseRefName: details.baseRefName,
            failingCheckNames: details.failingChecks.map(\.name),
            latestCommentAuthor: latestComment?.authorLogin,
            latestCommentBody: latestComment?.body,
            latestCommentUpdatedAt: latestComment?.updatedAt,
            bodyMarkdown: details.body
        )
    }

    private func scheduleFocusedEnrichmentIfNeeded(
        for loadState: AsyncState<FocusQueueState, WorkspaceErrorDisplay>,
        expectedEpoch: UInt64
    ) {
        enrichmentTask?.cancel()
        enrichmentTask = nil
        guard case .success(let queue, _) = loadState,
              let focused = queue.focusedTask,
              focused.item.kind == .pullRequest,
              let number = focused.item.number
        else {
            focusedPRDetails = nil
            focusedDetailTaskID = nil
            return
        }

        let taskID = focused.item.canonicalID
        if focusedDetailTaskID != taskID {
            focusedPRDetails = nil
            focusedDetailTaskID = nil
        }

        let owner = focused.item.repoOwner
        let repo = focused.item.repoName
        enrichmentTask = Task { [weak self] in
            guard let self else { return }
            do {
                let details = try await self.syncClient.fetchFocusedPRDetails(
                    owner: owner,
                    repo: repo,
                    number: number,
                    headSHA: nil
                )
                await self.storeFocusedDetails(details, for: taskID, expectedEpoch: expectedEpoch)
            } catch {
                // Lazy enrichment failures are non-fatal; base Focus Card remains intact.
            }
        }
    }

    private func storeFocusedDetails(
        _ details: FocusedPRDetails,
        for taskID: TaskCanonicalID,
        expectedEpoch: UInt64
    ) async {
        guard expectedEpoch == epoch else { return }
        guard case .success(let queue, _) = state.loadState,
              queue.focusedTask?.item.canonicalID == taskID
        else { return }
        focusedPRDetails = details
        focusedDetailTaskID = taskID
        state = WorkspaceCoreState(
            activeScope: state.activeScope,
            workspaces: state.workspaces,
            loadState: state.loadState,
            focusedDetail: currentFocusedDetail(for: state.loadState)
        )
        await observer(state)
    }

    // MARK: - Error Descriptions

    /// Errors thrown after an HTTP 200 (or outside HTTP transport) are not captured as error traces
    /// by `GitHubRequestExecutor`, so record them explicitly in the Activity Log.
    private static func requiresExplicitSyncActivityEntry(_ error: GitHubAPIError) -> Bool {
        switch error {
        case .decoding, .graphQLErrors, .notImplemented:
            return true
        case .unauthorized, .ssoRequired, .rateLimited, .forbidden, .notFound, .validationFailed, .serverError, .network:
            return false
        }
    }

    private func recordSyncFailureActivity(
        endpoint: String,
        status: SourceSyncStatus,
        httpStatus: Int?,
        summary: String,
        error: any Error,
        at timestamp: Date
    ) async {
        let outcome: ActivityOutcome = switch status {
        case .rateLimited, .ssoRequired, .permissionDenied:
            .warning
        case .error, .ok:
            .error
        }
        let rawDetails = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
        await onActivityEntry(
            ActivityEntry(
                timestamp: timestamp,
                category: .api,
                summary: SecretRedactor.redact(summary),
                endpointOrAction: endpoint,
                httpStatus: httpStatus,
                outcome: outcome,
                redactedDetails: SecretRedactor.redact(rawDetails)
            )
        )
    }

    private static func describeFailure(
        _ error: GitHubAPIError,
        sourceName: String
    ) -> (SourceSyncStatus, Int?, String, Date?) {
        switch error {
        case .rateLimited(_, let resetAt, _):
            return (.rateLimited, 403, "\(sourceName) rate-limited", resetAt)
        case .ssoRequired(let org, _):
            let suffix = org.map { " for \($0)" } ?? ""
            return (.ssoRequired, 403, "\(sourceName) requires SAML SSO authorization\(suffix)", nil)
        case .forbidden(let message, _):
            return (.permissionDenied, 403, "\(sourceName) unavailable: \(message)", nil)
        case .notFound:
            return (.permissionDenied, 404, "\(sourceName) unavailable on this account/repo", nil)
        case .unauthorized(let message):
            return (.error, 401, "\(sourceName) unauthorized: \(message)", nil)
        case .decoding(_, let message):
            return (.error, nil, "\(sourceName) failed to decode: \(message)", nil)
        case .serverError(let statusCode, let message):
            let suffix = message.map { ": \($0)" } ?? ""
            return (.error, statusCode, "\(sourceName) server error (HTTP \(statusCode))\(suffix)", nil)
        case .graphQLErrors(let items):
            let detail = items.map(\.message).joined(separator: "; ")
            let suffix = detail.isEmpty ? "" : ": \(detail)"
            return (.error, nil, "\(sourceName) GraphQL error\(suffix)", nil)
        case .network(_, let message):
            return (.error, nil, "\(sourceName) network error: \(message)", nil)
        case .validationFailed(let message, let details):
            let extra = details.isEmpty ? "" : " (\(details.joined(separator: "; ")))"
            return (.error, 422, "\(sourceName) validation failed: \(message)\(extra)", nil)
        case .notImplemented(let detail):
            return (.error, nil, "\(sourceName) failed to sync: \(detail)", nil)
        }
    }

    private static func mapFatalFailure(_ error: GitHubAPIError) -> (WorkspaceErrorDisplay, RetryDescriptor) {
        switch error {
        case .unauthorized(let message):
            return (
                WorkspaceErrorDisplay(title: "GitHub authorization expired", message: message),
                RetryDescriptor(label: "Re-authenticate", kind: .reauthenticate)
            )
        case .ssoRequired(let org, let url):
            let retry: RetryDescriptor = url.map { RetryDescriptor(label: "Authorize SSO", kind: .openSSO($0)) }
                ?? RetryDescriptor(label: "Try Again", kind: .refresh)
            return (
                WorkspaceErrorDisplay(
                    title: "SAML SSO authorization required",
                    message: "Authorize your GitHub token\(org.map { " for \($0)" } ?? "") and try again."
                ),
                retry
            )
        case .rateLimited(_, let resetAt, _):
            let note = resetAt.map { "Rate limit resets at \($0.formatted(date: .omitted, time: .shortened))." }
                ?? "GitHub API rate limit exceeded."
            return (
                WorkspaceErrorDisplay(title: "GitHub API rate-limited", message: note),
                RetryDescriptor(label: "Try Again", kind: .refresh)
            )
        default:
            return (
                WorkspaceErrorDisplay(title: "Couldn't load tasks from GitHub", message: "\(error)"),
                RetryDescriptor(label: "Try Again", kind: .refresh)
            )
        }
    }
}
