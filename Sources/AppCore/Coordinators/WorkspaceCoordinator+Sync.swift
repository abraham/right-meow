package import Domain
import Foundation
import GitHubAPI
import Storage

// MARK: - Concurrent source sync (GraphQL work, notifications, Copilot tasks)

extension WorkspaceCoordinator {
    private enum SourceSyncOutcome: Sendable {
        case succeeded
        case notModified
        case skippedFresh
        case failed(GitHubAPIError)
    }

    /// Targeted single-PR refresh triggered by a live Event Streams notification.
    /// Does not bump `epoch` (so an in-flight full workspace sync is undisturbed), honors `isFocusPinned`
    /// and passive hysteresis, and refreshes focused-#1 enrichment if the focused PR changed.
    package func refreshPullRequest(
        owner: String,
        repo: String,
        number: Int,
        canonicalID: TaskCanonicalID
    ) async {
        assertNotMainThread()
        guard let scope = state.activeScope,
            let login = currentUserLogin,
            scope.matches(repoOwner: owner)
        else { return }
        let capturedEpoch = epoch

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

        let outcomes = await withTaskGroup(of: SourceSyncOutcome.self) { group -> [SourceSyncOutcome] in
            group.addTask { [weak self] in
                guard let self else { return .skippedFresh }
                return await self.syncGraphQLWork(scope: scope, currentUserLogin: currentUserLogin)
            }
            for source in [Self.notificationsSource(syncClient), Self.copilotTasksSource(syncClient, scope: scope)] {
                group.addTask { [weak self] in
                    guard let self else { return .skippedFresh }
                    return await self.syncConditionalSource(
                        source,
                        scope: scope,
                        currentUserLogin: currentUserLogin,
                        trigger: trigger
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

        // Read once and reuse in `buildRankedLoadState` (avoids a duplicate SQLite read on every sync).
        // When the read fails and a source succeeded, `preloadedSnapshot` stays nil so `buildRankedLoadState`
        // retries and surfaces the cache-read error itself.
        let preloadedSnapshot = try? await cacheStore.loadWorkspaceSnapshot(scope: scope)
        let hasCachedItems = !(preloadedSnapshot?.items.isEmpty ?? true)
        if !anyHealthy && !hasCachedItems, let primaryError = fatalFailures.first {
            let (display, retry) = Self.mapFatalFailure(primaryError)
            hasActiveCopilotSessionInScope = false
            state = WorkspaceCoreState(
                activeScope: scope,
                workspaces: state.workspaces,
                loadState: .failure(display, previous: nil, retry: retry)
            )
            await observer(state)
            return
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
            workspaces: state.workspaces,
            loadState: updated.loadState,
            focusedDetail: currentFocusedDetail(for: updated.loadState)
        )
        await recordShownAsTopIfChanged(for: updated.loadState)
        await observer(state)
        scheduleFocusedEnrichmentIfNeeded(for: updated.loadState, expectedEpoch: capturedEpoch)
    }

    private func syncGraphQLWork(scope: WorkspaceScope, currentUserLogin: String) async -> SourceSyncOutcome {
        do {
            let batch = try await syncClient.fetchWorkspaceWork(scope: scope, currentUserLogin: currentUserLogin)
            let timestamp = now()
            var slices: [(slice: WorkSearchSlice, items: [TaskItem])] = [
                (.authoredPR, batch.authoredPRs),
                (.assignedPR, batch.assignedPRs),
                (.reviewRequested, batch.reviewRequestedPRs),
                (.assignedIssue, batch.assignedIssues),
                (.mention, batch.mentionedItems),
            ]
            if case .personal = scope {
                slices.append((.ownedRepo, batch.namespaceItems))
            }
            for entry in slices {
                let truncated = batch.isTruncatedBySource[entry.slice] ?? false
                try await cacheStore.applySourceSync(
                    accountLogin: currentUserLogin,
                    scope: scope,
                    sourceKind: Self.storageSourceKind(for: entry.slice),
                    items: entry.items,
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
                    sourceKind: .graphQLPartial,
                    status: status,
                    httpStatus: httpCode,
                    message: msg,
                    nextRetryAt: retryAt,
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
            }
            return .succeeded
        } catch is CancellationError {
            return .skippedFresh
        } catch {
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
        trigger: SyncTrigger
    ) async -> SourceSyncOutcome {
        let storedRecord = try? await validatorStore.validator(for: source.cacheKey)
        if trigger == .background, let storedRecord, now() < storedRecord.nextEligibleAt {
            return .skippedFresh
        }

        do {
            let response = try await source.fetch(storedRecord.map(HTTPValidator.init))
            let timestamp = now()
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
                return .succeeded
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
            try? await cacheStore.recordSourceFailure(
                scope: scope,
                sourceKind: sourceKind,
                status: .error,
                httpStatus: nil,
                message: error.localizedDescription,
                nextRetryAt: nil,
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

        let (status, httpCode, msg, retryAt) = Self.describeFailure(apiError, sourceName: sourceName)
        try? await cacheStore.recordSourceFailure(
            scope: scope,
            sourceKind: sourceKind,
            status: status,
            httpStatus: httpCode,
            message: msg,
            nextRetryAt: retryAt,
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
}
