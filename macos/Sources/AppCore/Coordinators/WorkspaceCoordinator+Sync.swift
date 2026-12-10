package import Domain
import Foundation
import GitHubAPI
import Storage

// MARK: - Concurrent source sync (GraphQL work, notifications, Copilot tasks)

extension WorkspaceCoordinator {
    static let primarySyncSources: [SourceKind] = [.graphQLWork, .notifications, .copilotTasks]
    static let initialSourceBackoffSeconds: TimeInterval = 30
    static let fallbackRateLimitBackoffSeconds: TimeInterval = 60
    static let maxSourceBackoffSeconds: TimeInterval = 600

    private enum SourceSyncOutcome: Sendable {
        case succeeded(hasSSOPartial: Bool = false)
        case notModified
        case skippedFresh
        case skippedCooldown
        case failed(GitHubAPIError)
    }

    /// Targeted single-PR refresh triggered by a live Event Streams notification (coalesced `eventTypes`).
    /// A discovered PR re-hydrates only the tiers those events can change (§7: one `nodes(ids:)` request); a PR the
    /// latest discovery didn't find (e.g. notification-only) falls back to a full single-PR refetch.
    /// Does not bump `epoch` (so an in-flight full workspace sync is undisturbed), honors `isFocusPinned`
    /// and passive hysteresis, and refreshes focused-#1 enrichment if the focused PR changed.
    package func refreshPullRequest(
        owner: String,
        repo: String,
        number: Int,
        canonicalID: TaskCanonicalID,
        eventTypes: Set<GitHubEventType> = []
    ) async {
        assertNotMainThread()
        guard let scope = state.activeScope,
            let login = currentUserLogin,
            scope.matches(repoOwner: owner)
        else { return }
        let capturedEpoch = epoch

        if plannedWorkScope == scope, let planned = plannedWorkNodes[canonicalID] {
            let request = WorkHydrationRequest(
                canonicalID: canonicalID,
                nodeID: planned.node.nodeID,
                kind: planned.node.kind,
                slices: planned.slices,
                tiers: Self.hydrationTiers(for: eventTypes)
            )
            guard await hydrateNodes([request], currentUserLogin: login, at: now()),
                capturedEpoch == epoch, !Task.isCancelled
            else { return }
            await publishRefreshedQueue(scope: scope, currentUserLogin: login, capturedEpoch: capturedEpoch)
            return
        }

        let refreshedPR: TaskItem?
        do {
            refreshedPR = try await syncClient.fetchPullRequest(
                owner: owner,
                repo: repo,
                number: number,
                currentUserLogin: login
            )
        } catch is CancellationError {
            return
        } catch let apiError as GitHubAPIError {
            if case .unauthorized = apiError {
                await onUnauthorized(.tokenExpiredOrRevoked)
            }
            return
        } catch {
            return
        }

        guard capturedEpoch == epoch, !Task.isCancelled, let refreshedPR else { return }

        do {
            try await cacheStore.updateCachedPullRequest(refreshedPR, scope: scope, fetchedAt: now())
        } catch {
            return
        }
        await publishRefreshedQueue(scope: scope, currentUserLogin: login, capturedEpoch: capturedEpoch)
    }

    /// Re-ranks from cache after a targeted refresh, keeping the current refreshing indicator.
    func publishRefreshedQueue(scope: WorkspaceScope, currentUserLogin login: String, capturedEpoch: UInt64) async {
        guard capturedEpoch == epoch, !Task.isCancelled else { return }
        let existingRefreshing: Bool =
            if case .success(_, let meta) = state.loadState {
                meta.isRefreshing
            } else {
                false
            }
        let updated = await buildRankedLoadState(
            scope: scope,
            currentUserLogin: login,
            isRefreshing: existingRefreshing,
            isFromCache: false,
            trigger: .background
        )
        guard capturedEpoch == epoch, !Task.isCancelled else { return }

        hasActiveCopilotSessionInScope = updated.hasActiveCopilotSession
        state = WorkspaceCoreState(
            activeScope: scope,
            workspaces: state.workspaces,
            loadState: updated.loadState,
            focusedDetail: currentFocusedDetail(for: updated.loadState)
        )
        await recordShownAsTopIfChanged(for: updated.loadState)
        await observer(state)
        scheduleFocusedEnrichmentIfNeeded(for: updated.loadState, expectedEpoch: capturedEpoch)
    }

    func performSync(
        capturedEpoch: UInt64,
        scope: WorkspaceScope,
        currentUserLogin: String,
        trigger: SyncTrigger
    ) async {
        assertNotMainThread()
        syncInFlightEpoch = capturedEpoch
        defer {
            if syncInFlightEpoch == capturedEpoch {
                syncInFlightEpoch = nil
            }
        }

        let nextRetryDates: [SourceKind: Date] =
            trigger == .manual ? [:] : ((try? await cacheStore.sourceNextRetryDates(scope: scope)) ?? [:])

        let outcomes = await withTaskGroup(of: SourceSyncOutcome.self) { group -> [SourceSyncOutcome] in
            let graphQLRetryAt = nextRetryDates[.graphQLWork]
            group.addTask { [weak self] in
                guard let self else { return .skippedFresh }
                return await self.syncGraphQLWork(
                    scope: scope,
                    currentUserLogin: currentUserLogin,
                    nextRetryAt: graphQLRetryAt,
                    capturedEpoch: capturedEpoch,
                    trigger: trigger
                )
            }
            for source in [Self.notificationsSource(syncClient), Self.copilotTasksSource(syncClient, scope: scope)] {
                let sourceRetryAt = nextRetryDates[source.kind]
                group.addTask { [weak self] in
                    guard let self else { return .skippedFresh }
                    return await self.syncConditionalSource(
                        source,
                        scope: scope,
                        currentUserLogin: currentUserLogin,
                        trigger: trigger,
                        nextRetryAt: sourceRetryAt
                    )
                }
            }

            var results: [SourceSyncOutcome] = []
            for await outcome in group {
                results.append(outcome)
            }
            return results
        }

        guard capturedEpoch == epoch, !Task.isCancelled else { return }

        // Check if any source signaled 401 unauthorized or SAML SSO, and update workspace-level failure streak.
        var fatalFailures: [GitHubAPIError] = []
        var anyHealthy = false
        var anyNetworkSuccess = false
        var anySkippedCooldown = false
        var anyRetryableFailure = false
        var anySSORequired = false
        for outcome in outcomes {
            switch outcome {
            case .succeeded(let hasSSOPartial):
                anyHealthy = true
                anyNetworkSuccess = true
                if hasSSOPartial {
                    anySSORequired = true
                }
            case .notModified:
                anyHealthy = true
                anyNetworkSuccess = true
            case .skippedFresh:
                anyHealthy = true
            case .skippedCooldown:
                anySkippedCooldown = true
            case .failed(let error):
                if case .unauthorized = error {
                    await onUnauthorized(.tokenExpiredOrRevoked)
                }
                if case .ssoRequired = error {
                    anySSORequired = true
                }
                if Self.isRetryableSyncFailure(error) {
                    anyRetryableFailure = true
                }
                fatalFailures.append(error)
            }
        }

        var resolvedWorkspaces = state.workspaces
        if anySSORequired {
            try? await cacheStore.updateWorkspaceSSOStatus(scope: scope, status: .ssoRequired)
            resolvedWorkspaces = Self.workspacesWithSSOStatus(resolvedWorkspaces, status: .ssoRequired, for: scope)
        } else if anyNetworkSuccess {
            try? await cacheStore.updateWorkspaceSSOStatus(scope: scope, status: .ok)
            resolvedWorkspaces = Self.workspacesWithSSOStatus(resolvedWorkspaces, status: .ok, for: scope)
        }

        if anyNetworkSuccess {
            consecutiveSyncFailures = 0
        } else if anyRetryableFailure {
            consecutiveSyncFailures += 1
        }

        // Read once and reuse in `buildRankedLoadState` (avoids a duplicate SQLite read on every sync).
        // When the read fails and a source succeeded, `preloadedSnapshot` stays nil so `buildRankedLoadState`
        // retries and surfaces the cache-read error itself.
        let preloadedSnapshot = try? await cacheStore.loadWorkspaceSnapshot(scope: scope)
        let hasCachedItems = !(preloadedSnapshot?.items.isEmpty ?? true)
        if !anyHealthy && !hasCachedItems {
            if let primaryError = fatalFailures.first {
                let (display, retry) = Self.mapFatalFailure(primaryError, scope: scope)
                hasActiveCopilotSessionInScope = false
                state = WorkspaceCoreState(
                    activeScope: scope,
                    workspaces: resolvedWorkspaces,
                    loadState: .failure(display, previous: nil, retry: retry)
                )
                await observer(state)
                return
            }
            if anySkippedCooldown, case .failure = state.loadState {
                return
            }
        }

        let updated = await buildRankedLoadState(
            scope: scope,
            currentUserLogin: currentUserLogin,
            isRefreshing: false,
            isFromCache: false,
            trigger: trigger,
            preloadedSnapshot: preloadedSnapshot
        )

        guard capturedEpoch == epoch, !Task.isCancelled else { return }
        hasActiveCopilotSessionInScope = updated.hasActiveCopilotSession
        state = WorkspaceCoreState(
            activeScope: scope,
            workspaces: resolvedWorkspaces,
            loadState: updated.loadState,
            focusedDetail: currentFocusedDetail(for: updated.loadState)
        )
        await recordShownAsTopIfChanged(for: updated.loadState)
        await observer(state)
        scheduleFocusedEnrichmentIfNeeded(for: updated.loadState, expectedEpoch: capturedEpoch)
    }

    /// Discover → plan → hydrate (docs/github-fetch-redesign.md §3): identity-only searches update slice membership,
    /// then only nodes that are new, changed, or past their tier TTLs are fetched with `nodes(ids:)`.
    private func syncGraphQLWork(
        scope: WorkspaceScope,
        currentUserLogin: String,
        nextRetryAt: Date?,
        capturedEpoch: UInt64,
        trigger: SyncTrigger
    ) async -> SourceSyncOutcome {
        if let nextRetryAt, now() < nextRetryAt {
            return .skippedCooldown
        }
        do {
            let discovery = try await syncClient.discoverWork(scope: scope, currentUserLogin: currentUserLogin)
            let timestamp = now()
            var slices: [WorkSearchSlice] = [.authoredPR, .assignedPR, .reviewRequested, .assignedIssue, .mention]
            if case .personal = scope {
                slices.append(.ownedRepo)
            }
            var planned: [TaskCanonicalID: PlannedWorkNode] = [:]
            for slice in slices {
                // A failed search has no entry, so its cached membership is kept until it succeeds again.
                guard let nodes = discovery.nodesBySlice[slice] else { continue }
                try await cacheStore.applyDiscovery(
                    accountLogin: currentUserLogin,
                    scope: scope,
                    sourceKind: Self.storageSourceKind(for: slice),
                    members: nodes.map { NodeMembership(identity: Self.nodeIdentity($0), sources: $0.sources) },
                    syncMeta: SourceSyncMetadata(
                        status: .ok,
                        attemptedAt: timestamp,
                        succeededAt: timestamp,
                        httpStatus: 200,
                        pagesFetched: 1,
                        isTruncated: discovery.isTruncatedBySlice[slice] ?? false
                    )
                )
                for node in nodes {
                    planned[node.canonicalID] = Self.merging(planned[node.canonicalID], node, slice: slice)
                }
            }

            if capturedEpoch == epoch {
                plannedWorkNodes = planned
                plannedWorkScope = scope
            }
            let states = try await cacheStore.nodeFetchStates(canonicalIDs: Array(planned.keys))
            let requests = HydrationPlanner.requests(
                for: Array(planned.values),
                states: states,
                now: timestamp,
                policy: hydrationPolicy,
                context: await hydrationContext(),
                forceRefresh: trigger == .manual
            )
            let isColdStart: Bool =
                if case .success(let queue, _) = state.loadState { queue.rankedTasks.isEmpty } else { true }
            let cacheStore = self.cacheStore
            let hydration = try await syncClient.hydrateWork(requests, currentUserLogin: currentUserLogin) {
                [weak self] batch in
                try? await cacheStore.upsertNodes(
                    accountLogin: currentUserLogin,
                    items: batch.items,
                    nodeIDs: batch.nodeIDs,
                    tiers: batch.tiers,
                    at: timestamp
                )
                if isColdStart, batch.remainingRequestCount > 0 {
                    await self?.publishHydrationProgress(
                        scope: scope, currentUserLogin: currentUserLogin, capturedEpoch: capturedEpoch)
                }
            }
            let partialErrors = discovery.partialErrors + hydration.partialErrors
            resetSourceFailureCount(scope: scope, sourceKind: .graphQLWork)
            try? await cacheStore.clearSourceFailure(scope: scope, sourceKind: .graphQLWork, at: timestamp)
            let hasSSOPartial = partialErrors.contains {
                if case .ssoRequired = $0 { return true }
                return false
            }
            if let partial = partialErrors.first {
                let (status, httpCode, msg, retryAt, actionURL) = Self.describeFailure(
                    partial, sourceName: "GraphQL work", scope: scope)
                try? await cacheStore.recordSourceFailure(
                    scope: scope,
                    sourceKind: .graphQLPartial,
                    status: status,
                    httpStatus: httpCode,
                    message: msg,
                    nextRetryAt: retryAt,
                    actionURL: actionURL,
                    at: timestamp
                )
                await recordSyncFailureActivity(
                    endpoint: Self.graphQLWorkEndpoint,
                    status: status,
                    httpStatus: httpCode,
                    summary: msg,
                    error: partial,
                    at: timestamp
                )
            } else {
                try? await cacheStore.clearSourceFailure(scope: scope, sourceKind: .graphQLPartial, at: timestamp)
            }
            return .succeeded(hasSSOPartial: hasSSOPartial)
        } catch is CancellationError {
            return .skippedFresh
        } catch {
            // Supersede any stale partial warning from an earlier sync without bumping `last_success_at`.
            try? await cacheStore.clearSourceFailure(scope: scope, sourceKind: .graphQLPartial, at: nil)
            return await recordSourceSyncFailure(
                error,
                scope: scope,
                sourceKind: .graphQLWork,
                sourceName: "GitHub work",
                endpoint: Self.graphQLWorkEndpoint
            )
        }
    }

    private static let graphQLWorkEndpoint = "GraphQL WorkspaceWork"

    private static func nodeIdentity(_ node: DiscoveredWorkNode) -> NodeIdentity {
        NodeIdentity(
            canonicalID: node.canonicalID,
            nodeID: node.nodeID,
            repoOwner: node.repoOwner,
            repoName: node.repoName,
            kind: node.kind,
            number: node.number,
            isOpen: node.isOpen,
            isDraft: node.isDraft,
            updatedAt: node.updatedAt
        )
    }

    private static func merging(
        _ existing: PlannedWorkNode?,
        _ node: DiscoveredWorkNode,
        slice: WorkSearchSlice
    ) -> PlannedWorkNode {
        guard let existing else { return PlannedWorkNode(node: node, slices: [slice]) }
        let merged = DiscoveredWorkNode(
            canonicalID: node.canonicalID,
            nodeID: node.nodeID,
            repoOwner: node.repoOwner,
            repoName: node.repoName,
            kind: node.kind,
            number: node.number,
            isOpen: node.isOpen,
            isDraft: node.isDraft,
            updatedAt: max(node.updatedAt, existing.node.updatedAt),
            sources: node.sources.union(existing.node.sources)
        )
        return PlannedWorkNode(node: merged, slices: existing.slices.union([slice]))
    }

    /// Cold start only: re-rank after each hydrated batch so the first card shows before every node is fetched.
    private func publishHydrationProgress(scope: WorkspaceScope, currentUserLogin: String, capturedEpoch: UInt64) async
    {
        guard capturedEpoch == epoch, !Task.isCancelled else { return }
        let updated = await buildRankedLoadState(
            scope: scope,
            currentUserLogin: currentUserLogin,
            isRefreshing: true,
            isFromCache: false,
            trigger: .background
        )
        guard capturedEpoch == epoch, !Task.isCancelled, case .success = updated.loadState else { return }
        hasActiveCopilotSessionInScope = updated.hasActiveCopilotSession
        state = WorkspaceCoreState(
            activeScope: scope,
            workspaces: state.workspaces,
            loadState: updated.loadState,
            focusedDetail: currentFocusedDetail(for: updated.loadState)
        )
        await observer(state)
    }

    private static func storageSourceKind(for slice: WorkSearchSlice) -> SourceKind {
        switch slice {
        case .authoredPR: .authoredPR
        case .assignedPR: .assignedPR
        case .reviewRequested: .reviewRequested
        case .assignedIssue: .assignedIssue
        case .mention: .mention
        case .ownedRepo: .ownedRepo
        }
    }

    /// A REST source synced with conditional requests (`ETag` / `If-Modified-Since`) and a persisted poll interval.
    private struct ConditionalSource: Sendable {
        let kind: SourceKind
        let displayName: String
        let endpoint: String
        let cacheKey: String
        let scopeKey: String
        /// Used when the stored validator has no poll interval.
        let defaultPollInterval: TimeInterval
        /// Floor GitHub requires between polls (e.g. `X-Poll-Interval` is never below 60s).
        let minimumPollInterval: TimeInterval
        /// Global endpoints return items from every owner and must be narrowed to the active workspace.
        let filtersToScope: Bool
        let fetch: @Sendable (HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>>
    }

    private static func notificationsSource(_ client: any GitHubSyncProviding) -> ConditionalSource {
        ConditionalSource(
            kind: .notifications,
            displayName: "Notifications",
            endpoint: "GET /notifications",
            cacheKey: "global|notifications",
            scopeKey: "global",
            defaultPollInterval: 60,
            minimumPollInterval: 60,
            filtersToScope: true,
            fetch: { validator in try await client.fetchNotifications(validator: validator) }
        )
    }

    private static func copilotTasksSource(_ client: any GitHubSyncProviding, scope: WorkspaceScope)
        -> ConditionalSource
    {
        ConditionalSource(
            kind: .copilotTasks,
            displayName: "Copilot tasks",
            endpoint: "GET /agents/tasks",
            cacheKey: "\(scope.scopeKey)|copilot_tasks",
            scopeKey: scope.scopeKey,
            defaultPollInterval: 30,
            minimumPollInterval: 0,
            filtersToScope: false,
            fetch: { validator in try await client.fetchCopilotTasks(scope: scope, validator: validator) }
        )
    }

    private func syncConditionalSource(
        _ source: ConditionalSource,
        scope: WorkspaceScope,
        currentUserLogin: String,
        trigger: SyncTrigger,
        nextRetryAt: Date?
    ) async -> SourceSyncOutcome {
        if let nextRetryAt, now() < nextRetryAt {
            return .skippedCooldown
        }
        let storedRecord = try? await validatorStore.validator(for: source.cacheKey)
        if trigger == .background, let storedRecord, now() < storedRecord.nextEligibleAt {
            return .skippedFresh
        }

        do {
            let response = try await source.fetch(storedRecord.map(HTTPValidator.init))
            let timestamp = now()
            resetSourceFailureCount(scope: scope, sourceKind: source.kind)
            switch response {
            case .notModified:
                try? await cacheStore.recordSourceNotModified(scope: scope, sourceKind: source.kind, at: timestamp)
                if let storedRecord {
                    let storedInterval =
                        storedRecord.pollIntervalSeconds.map(TimeInterval.init) ?? source.defaultPollInterval
                    let pollInterval = max(storedInterval, source.minimumPollInterval)
                    try? await validatorStore.upsert(storedRecord.refreshed(at: timestamp, pollInterval: pollInterval))
                }
                return .notModified

            case .modified(let page, let newValidator):
                let items =
                    source.filtersToScope
                    ? page.items.filter { scope.matches(repoOwner: $0.repoOwner) }
                    : page.items
                try await cacheStore.applySourceSync(
                    accountLogin: currentUserLogin,
                    scope: scope,
                    sourceKind: source.kind,
                    items: items,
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
                            newValidator,
                            cacheKey: source.cacheKey,
                            scopeKey: source.scopeKey,
                            sourceKind: source.kind,
                            requestFingerprint: source.endpoint
                        )
                    )
                }
                return .succeeded()
            }
        } catch is CancellationError {
            return .skippedFresh
        } catch {
            return await recordSourceSyncFailure(
                error,
                scope: scope,
                sourceKind: source.kind,
                sourceName: source.displayName,
                endpoint: source.endpoint
            )
        }
    }

    /// Records a failed source sync in `source_sync_state` (surfaced as a partial warning) and, when the
    /// request executor did not already trace it, in the Activity Log.
    private func recordSourceSyncFailure(
        _ error: any Error,
        scope: WorkspaceScope,
        sourceKind: SourceKind,
        sourceName: String,
        endpoint: String
    ) async -> SourceSyncOutcome {
        let timestamp = now()
        guard let apiError = error as? GitHubAPIError else {
            let failureCount = incrementSourceFailureCount(scope: scope, sourceKind: sourceKind)
            let retryAt = timestamp.addingTimeInterval(
                Self.exponentialBackoffDelay(
                    failureCount: failureCount,
                    baseSeconds: Self.initialSourceBackoffSeconds
                )
            )
            try? await cacheStore.recordSourceFailure(
                scope: scope,
                sourceKind: sourceKind,
                status: .error,
                httpStatus: nil,
                message: error.localizedDescription,
                nextRetryAt: retryAt,
                at: timestamp
            )
            await recordSyncFailureActivity(
                endpoint: endpoint,
                status: .error,
                httpStatus: nil,
                summary: "\(sourceName) failed to sync",
                error: error,
                at: timestamp
            )
            return .failed(.network(code: -1, message: error.localizedDescription))
        }

        let (status, httpCode, msg, serverRetryAt, actionURL) = Self.describeFailure(
            apiError, sourceName: sourceName, scope: scope)
        let retryAt = computeNextRetryDate(
            for: apiError,
            serverRetryAt: serverRetryAt,
            scope: scope,
            sourceKind: sourceKind,
            at: timestamp
        )
        try? await cacheStore.recordSourceFailure(
            scope: scope,
            sourceKind: sourceKind,
            status: status,
            httpStatus: httpCode,
            message: msg,
            nextRetryAt: retryAt,
            actionURL: actionURL,
            at: timestamp
        )
        if Self.requiresExplicitSyncActivityEntry(apiError) {
            await recordSyncFailureActivity(
                endpoint: endpoint,
                status: status,
                httpStatus: httpCode,
                summary: msg,
                error: apiError,
                at: timestamp
            )
        }
        return .failed(apiError)
    }

    private func computeNextRetryDate(
        for error: GitHubAPIError,
        serverRetryAt: Date?,
        scope: WorkspaceScope,
        sourceKind: SourceKind,
        at timestamp: Date
    ) -> Date? {
        switch error {
        case .rateLimited:
            let failureCount = incrementSourceFailureCount(scope: scope, sourceKind: sourceKind)
            if let serverRetryAt, serverRetryAt > timestamp {
                return serverRetryAt
            }
            let delay = Self.exponentialBackoffDelay(
                failureCount: failureCount,
                baseSeconds: Self.fallbackRateLimitBackoffSeconds
            )
            return timestamp.addingTimeInterval(delay)
        case .serverError(let code, _) where code >= 500:
            let failureCount = incrementSourceFailureCount(scope: scope, sourceKind: sourceKind)
            let delay = Self.exponentialBackoffDelay(
                failureCount: failureCount,
                baseSeconds: Self.initialSourceBackoffSeconds
            )
            return timestamp.addingTimeInterval(delay)
        case .network, .graphQLErrors:
            let failureCount = incrementSourceFailureCount(scope: scope, sourceKind: sourceKind)
            let delay = Self.exponentialBackoffDelay(
                failureCount: failureCount,
                baseSeconds: Self.initialSourceBackoffSeconds
            )
            return timestamp.addingTimeInterval(delay)
        default:
            return serverRetryAt
        }
    }

    private static func isRetryableSyncFailure(_ error: GitHubAPIError) -> Bool {
        switch error {
        case .rateLimited, .network, .graphQLErrors:
            return true
        case .serverError(let code, _):
            return code >= 500
        default:
            return false
        }
    }

    static func exponentialBackoffDelay(failureCount: Int, baseSeconds: TimeInterval) -> TimeInterval {
        let exponent = max(min(failureCount - 1, 6), 0)
        return min(baseSeconds * pow(2.0, Double(exponent)), maxSourceBackoffSeconds)
    }

    private func sourceFailureKey(scope: WorkspaceScope, sourceKind: SourceKind) -> String {
        "\(scope.scopeKey)|\(sourceKind.rawValue)"
    }

    private func incrementSourceFailureCount(scope: WorkspaceScope, sourceKind: SourceKind) -> Int {
        let key = sourceFailureKey(scope: scope, sourceKind: sourceKind)
        let next = (sourceFailureCounts[key] ?? 0) + 1
        sourceFailureCounts[key] = next
        return next
    }

    private func resetSourceFailureCount(scope: WorkspaceScope, sourceKind: SourceKind) {
        sourceFailureCounts.removeValue(forKey: sourceFailureKey(scope: scope, sourceKind: sourceKind))
    }
}
