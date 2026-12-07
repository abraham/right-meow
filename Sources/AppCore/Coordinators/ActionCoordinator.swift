public import Foundation
public import Domain
public import GitHubAPI
public import Storage

/// Coordinates all v1 in-app GitHub and local actions with single-flight protection,
/// zero auto-retries on mutations, immediate write-through cache patches, ETag invalidation,
/// redacted activity logging, and draft-preserving failure states.
public actor ActionCoordinator {
    public typealias NowFunction = @Sendable () -> Date
    public typealias Observer = @Sendable (ActionState) async -> Void

    private let actionClient: any GitHubActionProviding
    private let syncClient: any GitHubSyncProviding
    private let cacheStore: any GitHubCacheStore
    private let validatorStore: any HTTPValidatorStore
    private let userStateStore: any UserStateStore
    private let activityLogStore: any ActivityLogStore
    private let onPostActionAdvance: @Sendable () async -> Void
    private let onUnauthorized: @Sendable (AuthFailureReason) async -> Void
    private let now: NowFunction
    private var observer: Observer

    private var state: ActionState = .idle
    private var isSubmitting = false

    public init(
        actionClient: any GitHubActionProviding,
        syncClient: any GitHubSyncProviding,
        cacheStore: any GitHubCacheStore,
        validatorStore: any HTTPValidatorStore,
        userStateStore: any UserStateStore,
        activityLogStore: any ActivityLogStore,
        onPostActionAdvance: @escaping @Sendable () async -> Void = {},
        onUnauthorized: @escaping @Sendable (AuthFailureReason) async -> Void = { _ in },
        now: @escaping NowFunction = Date.init,
        observer: @escaping Observer = { _ in }
    ) {
        self.actionClient = actionClient
        self.syncClient = syncClient
        self.cacheStore = cacheStore
        self.validatorStore = validatorStore
        self.userStateStore = userStateStore
        self.activityLogStore = activityLogStore
        self.onPostActionAdvance = onPostActionAdvance
        self.onUnauthorized = onUnauthorized
        self.now = now
        self.observer = observer
    }

    public func setObserver(_ observer: @escaping Observer) {
        self.observer = observer
    }

    public func currentState() -> ActionState {
        assertNotMainThread()
        return state
    }

    public func isFocusPinned() -> Bool {
        assertNotMainThread()
        return state.isFocusPinned
    }

    public func resetToIdle() async {
        assertNotMainThread()
        state = .idle
        await observer(state)
    }

    // MARK: - GitHub Write Actions

    public func postComment(task: TaskItem, scope: WorkspaceScope, body: String, primarySignalID: String? = nil) async {
        assertNotMainThread()
        guard !isSubmitting, let number = task.number else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        await emit(.submitting(label: "Posting comment..."))
        let start = ContinuousClock.now
        do {
            try await actionClient.postComment(owner: task.repoOwner, repo: task.repoName, number: number, body: body)
            let timestamp = now()
            try? await cacheStore.applyOptimisticPatch(.recordCommented(canonicalID: task.canonicalID, updatedAt: timestamp))
            await recordActionSuccess(
                summary: "Commented on #\(number)",
                endpoint: "POST /repos/\(task.repoOwner)/\(task.repoName)/issues/\(number)/comments",
                start: start,
                primarySignalID: primarySignalID
            )
            await emit(.succeeded(SuccessFeedback(message: "Comment posted on #\(number)")))
            await onPostActionAdvance()
        } catch {
            await handleMutationFailure(
                error,
                summary: "Comment failed on #\(number)",
                endpoint: "POST /repos/\(task.repoOwner)/\(task.repoName)/issues/\(number)/comments",
                start: start,
                preservedDraft: body
            )
        }
    }

    public func submitPRReview(
        task: TaskItem,
        scope: WorkspaceScope,
        event: ReviewEvent,
        body: String?,
        primarySignalID: String? = nil
    ) async {
        assertNotMainThread()
        guard !isSubmitting, task.kind == .pullRequest, let number = task.number else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        await emit(.submitting(label: "Submitting review..."))
        let start = ContinuousClock.now
        do {
            try await actionClient.submitPullRequestReview(
                owner: task.repoOwner,
                repo: task.repoName,
                number: number,
                event: event,
                body: body
            )
            let timestamp = now()
            let decision: ReviewDecision = switch event {
            case .approve: .approved
            case .requestChanges: .changesRequested
            case .comment: .reviewRequired
            }
            try? await cacheStore.applyOptimisticPatch(
                .markReviewed(canonicalID: task.canonicalID, scope: scope, decision: decision, updatedAt: timestamp)
            )
            try? await validatorStore.invalidate(scope: scope, sourceKind: "review_requested")
            await recordActionSuccess(
                summary: "Submitted \(event.rawValue) review on PR #\(number)",
                endpoint: "POST /repos/\(task.repoOwner)/\(task.repoName)/pulls/\(number)/reviews",
                start: start,
                primarySignalID: primarySignalID
            )
            await emit(.succeeded(SuccessFeedback(message: "Review submitted on PR #\(number)")))
            await onPostActionAdvance()
        } catch {
            await handleMutationFailure(
                error,
                summary: "PR review failed on #\(number)",
                endpoint: "POST /repos/\(task.repoOwner)/\(task.repoName)/pulls/\(number)/reviews",
                start: start,
                preservedDraft: body
            )
        }
    }

    public func closeOrReopen(
        task: TaskItem,
        scope: WorkspaceScope,
        isClosing: Bool,
        issueReason: IssueStateReason?,
        primarySignalID: String? = nil
    ) async {
        assertNotMainThread()
        guard !isSubmitting, let number = task.number else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        let verb = isClosing ? "Closing" : "Reopening"
        await emit(.submitting(label: "\(verb) #\(number)..."))
        let start = ContinuousClock.now
        let isPR = task.kind == .pullRequest
        let endpoint = isPR
            ? "PATCH /repos/\(task.repoOwner)/\(task.repoName)/pulls/\(number)"
            : "PATCH /repos/\(task.repoOwner)/\(task.repoName)/issues/\(number)"

        do {
            if isPR {
                try await actionClient.updatePullRequestState(
                    owner: task.repoOwner,
                    repo: task.repoName,
                    number: number,
                    state: isClosing ? .closed : .open
                )
            } else {
                try await actionClient.updateIssueState(
                    owner: task.repoOwner,
                    repo: task.repoName,
                    number: number,
                    state: isClosing ? .closed : .open,
                    reason: isClosing ? issueReason : nil
                )
            }

            let timestamp = now()
            try? await cacheStore.applyOptimisticPatch(
                .setOpenState(canonicalID: task.canonicalID, isOpen: !isClosing, updatedAt: timestamp)
            )
            try? await validatorStore.invalidate(scope: scope, sourceKind: isPR ? "authored_pr" : "assigned_issue")
            await recordActionSuccess(
                summary: "\(isClosing ? "Closed" : "Reopened") \(isPR ? "PR" : "Issue") #\(number)",
                endpoint: endpoint,
                start: start,
                primarySignalID: primarySignalID
            )
            await emit(
                .succeeded(
                    SuccessFeedback(
                        message: "\(isClosing ? "Closed" : "Reopened") #\(number)",
                        undoLabel: isClosing ? "Undo / Reopen" : nil
                    )
                )
            )
            await onPostActionAdvance()
        } catch {
            await handleMutationFailure(
                error,
                summary: "\(verb) #\(number) failed",
                endpoint: endpoint,
                start: start,
                preservedDraft: nil
            )
        }
    }

    public func markNotificationRead(task: TaskItem, scope: WorkspaceScope, primarySignalID: String? = nil) async {
        assertNotMainThread()
        guard !isSubmitting, let threadID = task.notificationThreadID else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        await emit(.submitting(label: "Marking read..."))
        let start = ContinuousClock.now
        let endpoint = "PATCH /notifications/threads/\(threadID)"
        do {
            try await actionClient.markNotificationRead(threadID: threadID)
            try? await cacheStore.applyOptimisticPatch(.markNotificationRead(canonicalID: task.canonicalID, scope: scope))
            try? await validatorStore.invalidate(scope: scope, sourceKind: "notifications")
            await recordActionSuccess(
                summary: "Marked notification read (\(task.canonicalID.rawValue))",
                endpoint: endpoint,
                start: start,
                primarySignalID: primarySignalID
            )
            await emit(.succeeded(SuccessFeedback(message: "Marked read")))
            await onPostActionAdvance()
        } catch {
            await handleMutationFailure(error, summary: "Mark read failed", endpoint: endpoint, start: start, preservedDraft: nil)
        }
    }

    public func prepareCopilotDelegation(owner: String, repo: String) async throws -> RepoCapability {
        assertNotMainThread()
        let fullName = "\(owner)/\(repo)".lowercased()
        let current = now()
        if let cached = try await cacheStore.loadRepoCapability(repoFullName: fullName, now: current) {
            return cached
        }
        var fetched = try await syncClient.fetchRepoCopilotCapability(owner: owner, repo: repo)
        if fetched.copilotAvailable && fetched.branches.isEmpty {
            let branchCacheKey = "\(fullName)|branches"
            let branchValidator = (try? await validatorStore.validator(for: branchCacheKey)).map {
                HTTPValidator(
                    cacheKey: $0.cacheKey,
                    etag: $0.etag,
                    lastModified: $0.lastModified,
                    pollIntervalSeconds: $0.pollIntervalSeconds,
                    fetchedAt: $0.fetchedAt,
                    nextEligibleAt: $0.nextEligibleAt
                )
            }
            if let branchResponse = try? await syncClient.fetchRepoBranches(owner: owner, repo: repo, validator: branchValidator),
               case .modified(let branches, let newValidator) = branchResponse {
                if !branches.isEmpty {
                    try? await cacheStore.saveRepoBranches(
                        repoFullName: fetched.repoFullName,
                        branches: branches,
                        expiresAt: current.addingTimeInterval(3_600)
                    )
                    fetched = RepoCapability(
                        repoFullName: fetched.repoFullName,
                        copilotAvailable: fetched.copilotAvailable,
                        copilotBotGlobalID: fetched.copilotBotGlobalID,
                        defaultBranch: fetched.defaultBranch,
                        customAgents: fetched.customAgents,
                        branches: branches
                    )
                }
                if let newValidator {
                    try? await validatorStore.upsert(
                        HTTPValidatorRecord(
                            cacheKey: branchCacheKey,
                            scopeKey: fullName,
                            sourceKind: "repo_branches",
                            requestFingerprint: "GET /repos/\(owner)/\(repo)/branches",
                            etag: newValidator.etag,
                            lastModified: newValidator.lastModified,
                            pollIntervalSeconds: newValidator.pollIntervalSeconds,
                            fetchedAt: newValidator.fetchedAt,
                            nextEligibleAt: newValidator.nextEligibleAt
                        )
                    )
                }
            }
        }
        try? await cacheStore.saveRepoCapability(
            fetched,
            checkedAt: current,
            expiresAt: current.addingTimeInterval(86_400)
        )
        return fetched
    }

    public func loadWorkspaceRepositories(
        scope: WorkspaceScope,
        fallbackRepositories: [String] = []
    ) async -> [String] {
        assertNotMainThread()
        let current = now()
        var names = (try? await cacheStore.loadWorkspaceRepositories(scope: scope))?.map(\.fullName) ?? []

        let cacheKey = "\(scope.scopeKey)|workspace_repos"
        let storedValidator = try? await validatorStore.validator(for: cacheKey)
        let shouldFetch = names.isEmpty || (storedValidator.map { current >= $0.nextEligibleAt } ?? true)
        if shouldFetch {
            let apiValidator = storedValidator.map {
                HTTPValidator(
                    cacheKey: $0.cacheKey,
                    etag: $0.etag,
                    lastModified: $0.lastModified,
                    pollIntervalSeconds: $0.pollIntervalSeconds,
                    fetchedAt: $0.fetchedAt,
                    nextEligibleAt: $0.nextEligibleAt
                )
            }
            if let response = try? await syncClient.fetchWorkspaceRepositories(scope: scope, validator: apiValidator),
               case .modified(let repos, let newValidator) = response {
                try? await cacheStore.replaceWorkspaceRepositories(scope: scope, repos: repos, fetchedAt: current)
                names = repos.map(\.fullName)
                if let newValidator {
                    try? await validatorStore.upsert(
                        HTTPValidatorRecord(
                            cacheKey: cacheKey,
                            scopeKey: scope.scopeKey,
                            sourceKind: "workspace_repos",
                            requestFingerprint: "GET workspace repos",
                            etag: newValidator.etag,
                            lastModified: newValidator.lastModified,
                            pollIntervalSeconds: newValidator.pollIntervalSeconds,
                            fetchedAt: newValidator.fetchedAt,
                            nextEligibleAt: newValidator.nextEligibleAt
                        )
                    )
                }
            }
        }

        var seen: Set<String> = []
        var merged: [String] = []
        for candidate in names + fallbackRepositories {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                merged.append(trimmed)
            }
        }
        return merged
    }

    public func assignIssueToCopilot(
        task: TaskItem,
        scope: WorkspaceScope,
        assignment: CopilotIssueAssignment,
        primarySignalID: String? = nil
    ) async {
        assertNotMainThread()
        guard !isSubmitting, let number = task.number else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        await emit(.submitting(label: "Assigning to Copilot..."))
        let start = ContinuousClock.now
        let endpoint = "POST /repos/\(task.repoOwner)/\(task.repoName)/issues/\(number)/assignees"
        do {
            try await actionClient.assignIssueToCopilot(
                owner: task.repoOwner,
                repo: task.repoName,
                number: number,
                assignment: assignment
            )
            let timestamp = now()
            try? await cacheStore.applyOptimisticPatch(
                .recordCopilotAssigned(
                    canonicalID: task.canonicalID,
                    scope: scope,
                    taskID: "issue-\(number)",
                    updatedAt: timestamp
                )
            )
            try? await validatorStore.invalidate(scope: scope, sourceKind: "copilot_tasks")
            await recordActionSuccess(
                summary: "Assigned Issue #\(number) to Copilot",
                endpoint: endpoint,
                start: start,
                primarySignalID: primarySignalID
            )
            await emit(.succeeded(SuccessFeedback(message: "Assigned Issue #\(number) to Copilot")))
            await onPostActionAdvance()
        } catch {
            await handleMutationFailure(
                error,
                summary: "Copilot assignment failed for #\(number)",
                endpoint: endpoint,
                start: start,
                preservedDraft: assignment.customInstructions
            )
        }
    }

    public func startStandaloneCopilotTask(
        owner: String,
        repo: String,
        scope: WorkspaceScope,
        accountLogin: String,
        request: StartCopilotTaskRequest
    ) async {
        assertNotMainThread()
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        await emit(.submitting(label: "Starting Copilot task..."))
        let start = ContinuousClock.now
        let endpoint = "POST /agents/repos/\(owner)/\(repo)/tasks"
        do {
            let created = try await actionClient.startCopilotTask(owner: owner, repo: repo, request: request)
            let timestamp = now()
            try? await cacheStore.applySourceSync(
                accountLogin: accountLogin,
                scope: scope,
                sourceKind: "copilot_tasks",
                items: [created],
                syncMeta: SourceSyncMetadata(
                    status: .ok,
                    attemptedAt: timestamp,
                    succeededAt: timestamp,
                    httpStatus: 201,
                    pagesFetched: 1,
                    isTruncated: true // Don't prune existing cached tasks from a single create response.
                )
            )
            try? await validatorStore.invalidate(scope: scope, sourceKind: "copilot_tasks")
            await recordActionSuccess(
                summary: "Started Copilot task in \(owner)/\(repo)",
                endpoint: endpoint,
                start: start,
                primarySignalID: nil
            )
            await emit(.succeeded(SuccessFeedback(message: "Started Copilot task")))
            await onPostActionAdvance()
        } catch {
            await handleMutationFailure(
                error,
                summary: "Starting Copilot task failed",
                endpoint: endpoint,
                start: start,
                preservedDraft: request.prompt
            )
        }
    }

    // MARK: - Local Actions

    public func snooze(task: TaskItem, scope: WorkspaceScope, until: Date, primarySignalID: String? = nil) async {
        assertNotMainThread()
        let current = now()
        try? await userStateStore.snooze(
            canonicalID: task.canonicalID,
            scope: scope,
            title: task.title,
            until: until,
            now: current
        )
        if let signal = primarySignalID {
            try? await userStateStore.recordRankingDiagnostic(signalID: signal, event: .snoozed, now: current)
        }
        await activityLogStore.append(
            ActivityEntry(
                timestamp: current,
                category: .action,
                summary: "Snoozed \(task.title)",
                endpointOrAction: "Local.snooze",
                outcome: .ok
            )
        )
        await onPostActionAdvance()
    }

    public func unsnooze(canonicalID: TaskCanonicalID) async {
        assertNotMainThread()
        try? await userStateStore.unsnooze(canonicalID: canonicalID)
        await activityLogStore.append(
            ActivityEntry(
                timestamp: now(),
                category: .action,
                summary: "Woke snoozed task \(canonicalID.rawValue)",
                endpointOrAction: "Local.unsnooze",
                outcome: .ok
            )
        )
        await onPostActionAdvance()
    }

    // MARK: - Rejected Requests

    public func rejectInvalidRequest(summary: String, message: String, preservedDraft: String?) async {
        assertNotMainThread()
        guard !isSubmitting else { return }
        await activityLogStore.append(
            ActivityEntry(
                timestamp: now(),
                category: .action,
                summary: summary,
                endpointOrAction: "Local.validation",
                outcome: .error,
                redactedDetails: message
            )
        )
        await emit(.failed(ActionErrorDisplay(message: message, isRetryable: false), preservedDraft: preservedDraft))
    }

    // MARK: - Helpers

    private func emit(_ newState: ActionState) async {
        state = newState
        await observer(newState)
    }

    private func recordActionSuccess(
        summary: String,
        endpoint: String,
        start: ContinuousClock.Instant,
        primarySignalID: String?
    ) async {
        let elapsedMs = Self.elapsedMilliseconds(since: start)
        let current = now()
        if let signal = primarySignalID {
            try? await userStateStore.recordRankingDiagnostic(signalID: signal, event: .acted, now: current)
        }
        await activityLogStore.append(
            ActivityEntry(
                timestamp: current,
                category: .action,
                summary: summary,
                endpointOrAction: endpoint,
                durationMilliseconds: elapsedMs,
                outcome: .ok
            )
        )
    }

    private func handleMutationFailure(
        _ error: any Error,
        summary: String,
        endpoint: String,
        start: ContinuousClock.Instant,
        preservedDraft: String?
    ) async {
        let elapsedMs = Self.elapsedMilliseconds(since: start)
        let message: String
        var httpStatus: Int?
        if let apiError = error as? GitHubAPIError {
            switch apiError {
            case .unauthorized(let msg):
                httpStatus = 401
                message = "HTTP 401: \(msg)"
                await onUnauthorized(.tokenExpiredOrRevoked)
            case .validationFailed(let msg, _):
                httpStatus = 422
                message = "HTTP 422: \(msg)"
            case .forbidden(let msg, _):
                httpStatus = 403
                message = "HTTP 403: \(msg)"
            case .rateLimited(_, _, _):
                httpStatus = 429
                message = "GitHub rate limit exceeded. Try again shortly."
            case .serverError(let code, let msg):
                httpStatus = code
                message = "HTTP \(code): \(msg ?? "GitHub server error")"
            default:
                message = "\(apiError)"
            }
        } else {
            message = error.localizedDescription
        }

        await activityLogStore.append(
            ActivityEntry(
                timestamp: now(),
                category: .action,
                summary: summary,
                endpointOrAction: endpoint,
                httpStatus: httpStatus,
                durationMilliseconds: elapsedMs,
                outcome: .error,
                redactedDetails: message
            )
        )
        await emit(.failed(ActionErrorDisplay(message: message, isRetryable: true), preservedDraft: preservedDraft))
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let dur = start.duration(to: .now)
        return Int(dur.components.seconds * 1000) + Int(dur.components.attoseconds / 1_000_000_000_000_000)
    }
}
