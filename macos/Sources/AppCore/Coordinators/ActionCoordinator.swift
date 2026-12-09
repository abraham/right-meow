package import Domain
package import Foundation
package import GitHubAPI
package import Storage

/// Coordinates all v1 in-app GitHub and local actions with single-flight protection,
/// zero auto-retries on mutations, immediate write-through cache patches, ETag invalidation,
/// redacted activity logging, and draft-preserving failure states.
package actor ActionCoordinator {
    package typealias NowFunction = @Sendable () -> Date
    package typealias Observer = @Sendable (ActionState) async -> Void

    private let actionClient: any GitHubActionProviding
    private let syncClient: any GitHubSyncProviding
    private let cacheStore: any GitHubCacheStore
    private let validatorStore: any HTTPValidatorStore
    private let userStateStore: any UserStateStore
    private let activityLogStore: any ActivityLogStore
    private let onPostActionAdvance: @Sendable () async -> Void
    private let onUnauthorized: @Sendable (AuthFailureReason) async -> Void
    private let onSSORequired: @Sendable (WorkspaceScope) async -> Void
    private let now: NowFunction
    private var observer: Observer

    private var state: ActionState = .idle
    private var isSubmitting = false

    package init(
        actionClient: any GitHubActionProviding,
        syncClient: any GitHubSyncProviding,
        cacheStore: any GitHubCacheStore,
        validatorStore: any HTTPValidatorStore,
        userStateStore: any UserStateStore,
        activityLogStore: any ActivityLogStore,
        onPostActionAdvance: @escaping @Sendable () async -> Void = {},
        onUnauthorized: @escaping @Sendable (AuthFailureReason) async -> Void = { _ in },
        onSSORequired: @escaping @Sendable (WorkspaceScope) async -> Void = { _ in },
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
        self.onSSORequired = onSSORequired
        self.now = now
        self.observer = observer
    }

    package func setObserver(_ observer: @escaping Observer) {
        self.observer = observer
    }

    package func currentState() -> ActionState {
        assertNotMainThread()
        return state
    }

    package func isFocusPinned() -> Bool {
        assertNotMainThread()
        return state.isFocusPinned
    }

    package func resetToIdle() async {
        assertNotMainThread()
        state = .idle
        await observer(state)
    }

    // MARK: - GitHub Write Actions

    package func postComment(
        task: TaskItem, scope: WorkspaceScope, body: String, primarySignalID: RankingSignalID? = nil
    ) async {
        assertNotMainThread()
        guard !isSubmitting, let number = task.number else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        await emit(.submitting(label: "Posting comment..."))
        let start = ContinuousClock.now
        do {
            try await actionClient.postComment(owner: task.repoOwner, repo: task.repoName, number: number, body: body)
            let timestamp = now()
            try? await cacheStore.applyOptimisticPatch(
                .recordCommented(canonicalID: task.canonicalID, updatedAt: timestamp))
            await recordActionSuccess(
                summary: "Commented on #\(number)",
                endpoint: "POST /repos/\(task.repoOwner)/\(task.repoName)/issues/\(number)/comments",
                start: start,
                webURL: task.url,
                primarySignalID: primarySignalID
            )
            await markActiveNotificationDoneIfNeeded(for: task, scope: scope)
            await emit(.succeeded(SuccessFeedback(message: "Comment posted on #\(number)")))
            await onPostActionAdvance()
        } catch {
            await handleMutationFailure(
                error,
                scope: scope,
                summary: "Comment failed on #\(number)",
                endpoint: "POST /repos/\(task.repoOwner)/\(task.repoName)/issues/\(number)/comments",
                start: start,
                webURL: task.url,
                preservedDraft: body
            )
        }
    }

    package func submitPRReview(
        task: TaskItem,
        scope: WorkspaceScope,
        event: ReviewEvent,
        body: String?,
        primarySignalID: RankingSignalID? = nil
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
            let (decision, reviewLabel): (ReviewDecision, String) =
                switch event {
                case .approve: (.approved, "approving")
                case .requestChanges: (.changesRequested, "change-request")
                case .comment: (.reviewRequired, "comment")
                }
            try? await cacheStore.applyOptimisticPatch(
                .markReviewed(canonicalID: task.canonicalID, scope: scope, decision: decision, updatedAt: timestamp)
            )
            try? await validatorStore.invalidate(scope: scope, sourceKind: .reviewRequested)
            await recordActionSuccess(
                summary: "Submitted \(reviewLabel) review on PR #\(number)",
                endpoint: "POST /repos/\(task.repoOwner)/\(task.repoName)/pulls/\(number)/reviews",
                start: start,
                webURL: task.url,
                primarySignalID: primarySignalID
            )
            await markActiveNotificationDoneIfNeeded(for: task, scope: scope)
            await emit(.succeeded(SuccessFeedback(message: "Review submitted on PR #\(number)")))
            await onPostActionAdvance()
        } catch {
            await handleMutationFailure(
                error,
                scope: scope,
                summary: "PR review failed on #\(number)",
                endpoint: "POST /repos/\(task.repoOwner)/\(task.repoName)/pulls/\(number)/reviews",
                start: start,
                webURL: task.url,
                preservedDraft: body
            )
        }
    }

    package func closeOrReopen(
        task: TaskItem,
        scope: WorkspaceScope,
        isClosing: Bool,
        issueReason: IssueStateReason?,
        primarySignalID: RankingSignalID? = nil,
        shouldMarkNotificationDone: Bool = true
    ) async {
        assertNotMainThread()
        guard !isSubmitting, let number = task.number else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        let verb = isClosing ? "Closing" : "Reopening"
        await emit(.submitting(label: "\(verb) #\(number)..."))
        let start = ContinuousClock.now
        let isPR = task.kind == .pullRequest
        let endpoint =
            isPR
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
            try? await validatorStore.invalidate(scope: scope, sourceKind: isPR ? .authoredPR : .assignedIssue)
            await recordActionSuccess(
                summary: "\(isClosing ? "Closed" : "Reopened") \(isPR ? "PR" : "Issue") #\(number)",
                endpoint: endpoint,
                start: start,
                webURL: task.url,
                primarySignalID: primarySignalID
            )
            if shouldMarkNotificationDone {
                await markActiveNotificationDoneIfNeeded(for: task, scope: scope)
            }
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
                scope: scope,
                summary: "\(verb) #\(number) failed",
                endpoint: endpoint,
                start: start,
                webURL: task.url,
                preservedDraft: nil
            )
        }
    }

    /// Merge options for the confirmation sheet; always fetched fresh so the confirmed head commit is current.
    package func preparePullRequestMerge(owner: String, repo: String, number: Int) async throws
        -> PullRequestMergeOptions
    {
        assertNotMainThread()
        return try await syncClient.fetchPullRequestMergeOptions(owner: owner, repo: repo, number: number)
    }

    /// Merges with the confirmed head commit. There is no Undo: a merge can't be reverted from the app.
    package func mergePullRequest(
        task: TaskItem,
        scope: WorkspaceScope,
        method: MergeMethod,
        expectedHeadSHA: String,
        primarySignalID: RankingSignalID? = nil
    ) async {
        assertNotMainThread()
        guard !isSubmitting, task.kind == .pullRequest, let number = task.number else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        await emit(.submitting(label: "Merging #\(number)..."))
        let start = ContinuousClock.now
        let endpoint = "PUT /repos/\(task.repoOwner)/\(task.repoName)/pulls/\(number)/merge"
        do {
            try await actionClient.mergePullRequest(
                owner: task.repoOwner,
                repo: task.repoName,
                number: number,
                method: method,
                expectedHeadSHA: expectedHeadSHA
            )
            let timestamp = now()
            try? await cacheStore.applyOptimisticPatch(
                .setOpenState(canonicalID: task.canonicalID, isOpen: false, updatedAt: timestamp)
            )
            try? await validatorStore.invalidate(scope: scope, sourceKind: .authoredPR)
            await recordActionSuccess(
                summary: "Merged PR #\(number)",
                endpoint: endpoint,
                start: start,
                webURL: task.url,
                primarySignalID: primarySignalID
            )
            await markActiveNotificationDoneIfNeeded(for: task, scope: scope)
            await emit(.succeeded(SuccessFeedback(message: "Merged #\(number)")))
            await onPostActionAdvance()
        } catch {
            await handleMutationFailure(
                error,
                scope: scope,
                summary: "Merging #\(number) failed",
                endpoint: endpoint,
                start: start,
                webURL: task.url,
                preservedDraft: nil
            )
        }
    }

    /// Approves pending GitHub Actions workflow runs on the PR's current head commit.
    /// Uses `/approve` for fork PRs and falls back to `/rerun` when GitHub rejects `/approve` on same-repo
    /// (e.g. Copilot coding agent) PRs.
    package func approveWorkflows(
        task: TaskItem, scope: WorkspaceScope, primarySignalID: RankingSignalID? = nil
    ) async {
        assertNotMainThread()
        guard !isSubmitting, task.kind == .pullRequest, let number = task.number else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        await emit(.submitting(label: "Approving workflows..."))
        let start = ContinuousClock.now
        var endpoint = "POST /repos/\(task.repoOwner)/\(task.repoName)/actions/runs/approve"
        do {
            let pending = try await syncClient.fetchPullRequestPendingWorkflows(
                owner: task.repoOwner,
                repo: task.repoName,
                number: number
            )
            var approvedCount = 0
            for runID in pending.runIDs {
                endpoint = "POST /repos/\(task.repoOwner)/\(task.repoName)/actions/runs/\(runID)/approve"
                do {
                    try await actionClient.approveWorkflowRun(
                        owner: task.repoOwner,
                        repo: task.repoName,
                        runID: runID
                    )
                    approvedCount += 1
                } catch let apiError as GitHubAPIError {
                    guard case .forbidden(let message, _) = apiError else {
                        throw apiError
                    }
                    if !pending.isCrossRepository {
                        endpoint = "POST /repos/\(task.repoOwner)/\(task.repoName)/actions/runs/\(runID)/rerun"
                        try await actionClient.rerunWorkflowRun(
                            owner: task.repoOwner,
                            repo: task.repoName,
                            runID: runID
                        )
                        approvedCount += 1
                    } else if approvedCount > 0, message.lowercased().contains("not waiting for approval") {
                        // Approving the first run on a fork PR can approve sibling runs on the same commit.
                        continue
                    } else {
                        throw apiError
                    }
                }
            }

            let timestamp = now()
            try? await cacheStore.applyOptimisticPatch(
                .markWorkflowsApproved(canonicalID: task.canonicalID, updatedAt: timestamp)
            )
            let summary: String
            let feedbackMessage: String
            switch approvedCount {
            case 0:
                summary = "No workflows awaiting approval on PR #\(number)"
                feedbackMessage = "Workflows already approved on #\(number)"
            case 1:
                summary = "Approved 1 workflow on PR #\(number)"
                feedbackMessage = "Approved workflow on #\(number)"
            default:
                summary = "Approved \(approvedCount) workflows on PR #\(number)"
                feedbackMessage = "Approved \(approvedCount) workflows on #\(number)"
            }
            await recordActionSuccess(
                summary: summary,
                endpoint: endpoint,
                start: start,
                webURL: task.url,
                primarySignalID: primarySignalID
            )
            await emit(.succeeded(SuccessFeedback(message: feedbackMessage)))
            await onPostActionAdvance()
        } catch {
            await handleMutationFailure(
                error,
                scope: scope,
                summary: "Approving workflows failed on #\(number)",
                endpoint: endpoint,
                start: start,
                webURL: task.url,
                preservedDraft: nil
            )
        }
    }

    package func markNotificationDone(
        task: TaskItem, scope: WorkspaceScope, primarySignalID: RankingSignalID? = nil
    ) async {
        assertNotMainThread()
        guard !isSubmitting, let threadID = task.notificationThreadID, !threadID.isEmpty else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        await emit(.submitting(label: "Marking done..."))
        let start = ContinuousClock.now
        let endpoint = "DELETE /notifications/threads/\(threadID)"
        do {
            try await actionClient.markNotificationDone(threadID: threadID)
            try? await cacheStore.applyOptimisticPatch(
                .markNotificationDone(canonicalID: task.canonicalID, scope: scope))
            try? await validatorStore.invalidate(scope: scope, sourceKind: .notifications)
            await recordActionSuccess(
                summary: "Marked notification done (\(task.canonicalID.rawValue))",
                endpoint: endpoint,
                start: start,
                webURL: task.url,
                primarySignalID: primarySignalID
            )
            await emit(.succeeded(SuccessFeedback(message: "Marked done")))
            await onPostActionAdvance()
        } catch {
            await handleMutationFailure(
                error,
                scope: scope,
                summary: "Mark done failed",
                endpoint: endpoint,
                start: start,
                webURL: task.url,
                preservedDraft: nil
            )
        }
    }

    package func prepareCopilotDelegation(owner: String, repo: String) async throws -> RepoCapability {
        assertNotMainThread()
        let fullName = "\(owner)/\(repo)".lowercased()
        let current = now()
        let capability: RepoCapability
        if let cached = try await cacheStore.loadRepoCapability(repoFullName: fullName, now: current) {
            capability = cached
        } else {
            capability = try await syncClient.fetchRepoCopilotCapability(owner: owner, repo: repo)
            // Must be saved before branches: `saveRepoBranches` updates this row.
            try? await cacheStore.saveRepoCapability(
                capability,
                checkedAt: current,
                expiresAt: current.addingTimeInterval(86_400)
            )
        }
        // Branches expire sooner than the capability, so revalidate them whenever they are missing.
        guard capability.copilotAvailable, capability.branches.isEmpty,
            let branches = await revalidateRepoBranches(owner: owner, repo: repo, fullName: fullName, now: current),
            !branches.isEmpty
        else {
            return capability
        }
        return RepoCapability(
            repoFullName: capability.repoFullName,
            copilotAvailable: capability.copilotAvailable,
            copilotBotGlobalID: capability.copilotBotGlobalID,
            defaultBranch: capability.defaultBranch,
            customAgents: capability.customAgents,
            branches: branches
        )
    }

    /// Best-effort branch list for the delegation sheet. Sends the stored validator, reuses the stored list on `304`,
    /// and refetches without a validator when a `304` has no stored list to reuse.
    private func revalidateRepoBranches(owner: String, repo: String, fullName: String, now current: Date) async
        -> [String]?
    {
        let cacheKey = "\(fullName)|branches"
        let validator = (try? await validatorStore.validator(for: cacheKey)).map(HTTPValidator.init)
        var response = try? await syncClient.fetchRepoBranches(owner: owner, repo: repo, validator: validator)
        if case .notModified = response {
            let stored = (try? await cacheStore.loadRepoBranches(repoFullName: fullName)) ?? []
            if !stored.isEmpty {
                try? await cacheStore.saveRepoBranches(
                    repoFullName: fullName,
                    branches: stored,
                    expiresAt: current.addingTimeInterval(3_600)
                )
                return stored
            }
            response = try? await syncClient.fetchRepoBranches(owner: owner, repo: repo, validator: nil)
        }
        guard case .modified(let branches, let newValidator) = response else { return nil }
        if !branches.isEmpty {
            try? await cacheStore.saveRepoBranches(
                repoFullName: fullName,
                branches: branches,
                expiresAt: current.addingTimeInterval(3_600)
            )
        }
        if let newValidator {
            try? await validatorStore.upsert(
                HTTPValidatorRecord(
                    newValidator,
                    cacheKey: cacheKey,
                    scopeKey: fullName,
                    sourceKind: .repoBranches,
                    requestFingerprint: "GET /repos/\(owner)/\(repo)/branches"
                )
            )
        }
        return branches
    }

    package func loadWorkspaceRepositories(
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
            let apiValidator = storedValidator.map(HTTPValidator.init)
            if let response = try? await syncClient.fetchWorkspaceRepositories(scope: scope, validator: apiValidator),
                case .modified(let repos, let newValidator) = response
            {
                try? await cacheStore.replaceWorkspaceRepositories(scope: scope, repos: repos, fetchedAt: current)
                names = repos.map(\.fullName)
                if let newValidator {
                    try? await validatorStore.upsert(
                        HTTPValidatorRecord(
                            newValidator,
                            cacheKey: cacheKey,
                            scopeKey: scope.scopeKey,
                            sourceKind: .workspaceRepos,
                            requestFingerprint: "GET workspace repos"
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

    package func assignIssueToCopilot(
        task: TaskItem,
        scope: WorkspaceScope,
        assignment: CopilotIssueAssignment,
        primarySignalID: RankingSignalID? = nil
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
            try? await validatorStore.invalidate(scope: scope, sourceKind: .copilotTasks)
            await recordActionSuccess(
                summary: "Assigned Issue #\(number) to Copilot",
                endpoint: endpoint,
                start: start,
                webURL: task.url,
                primarySignalID: primarySignalID
            )
            await markActiveNotificationDoneIfNeeded(for: task, scope: scope)
            await emit(.succeeded(SuccessFeedback(message: "Assigned Issue #\(number) to Copilot")))
            await onPostActionAdvance()
        } catch {
            await handleMutationFailure(
                error,
                scope: scope,
                summary: "Copilot assignment failed for #\(number)",
                endpoint: endpoint,
                start: start,
                webURL: task.url,
                preservedDraft: assignment.customInstructions
            )
        }
    }

    package func startStandaloneCopilotTask(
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
                sourceKind: .copilotTasks,
                items: [created],
                syncMeta: SourceSyncMetadata(
                    status: .ok,
                    attemptedAt: timestamp,
                    succeededAt: timestamp,
                    httpStatus: 201,
                    pagesFetched: 1,
                    isTruncated: true  // Don't prune existing cached tasks from a single create response.
                )
            )
            try? await validatorStore.invalidate(scope: scope, sourceKind: .copilotTasks)
            await recordActionSuccess(
                summary: "Started Copilot task in \(owner)/\(repo)",
                endpoint: endpoint,
                start: start,
                webURL: created.url,
                primarySignalID: nil
            )
            await emit(.succeeded(SuccessFeedback(message: "Started Copilot task")))
            await onPostActionAdvance()
        } catch {
            await handleMutationFailure(
                error,
                scope: scope,
                summary: "Starting Copilot task failed",
                endpoint: endpoint,
                start: start,
                webURL: URL(string: "https://github.com/\(owner)/\(repo)"),
                preservedDraft: request.prompt
            )
        }
    }

    // MARK: - Local Actions

    package func snooze(
        task: TaskItem, scope: WorkspaceScope, until: Date, primarySignalID: RankingSignalID? = nil
    ) async {
        assertNotMainThread()
        let current = now()
        do {
            try await userStateStore.snooze(
                canonicalID: task.canonicalID,
                scope: scope,
                title: task.title,
                until: until,
                now: current
            )
        } catch {
            await reportLocalFailure(
                summary: "Snooze failed for \(task.title)",
                message: "Couldn't snooze “\(task.title)”: \(error.localizedDescription)",
                action: "Local.snooze"
            )
            return
        }
        if let signal = primarySignalID {
            try? await userStateStore.recordRankingDiagnostic(
                signalID: signal.rawValue, event: .snoozed, now: current)
        }
        await activityLogStore.append(
            ActivityEntry(
                timestamp: current,
                category: .action,
                summary: "Snoozed \(task.title)",
                endpointOrAction: "Local.snooze",
                outcome: .ok,
                webURL: task.url
            )
        )
        await onPostActionAdvance()
    }

    package func unsnooze(canonicalID: TaskCanonicalID) async {
        assertNotMainThread()
        do {
            try await userStateStore.unsnooze(canonicalID: canonicalID)
        } catch {
            await reportLocalFailure(
                summary: "Waking snoozed task failed",
                message: "Couldn't wake the snoozed task: \(error.localizedDescription)",
                action: "Local.unsnooze"
            )
            return
        }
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

    package func unsnoozeAll() async {
        assertNotMainThread()
        let snoozed: [SnoozedTask]
        do {
            snoozed = try await userStateStore.allActiveSnoozes(now: now())
        } catch {
            await reportLocalFailure(
                summary: "Waking snoozed tasks failed",
                message: "Couldn't load your snoozed tasks: \(error.localizedDescription)",
                action: "Local.unsnoozeAll"
            )
            return
        }

        var firstError: (any Error)?
        var failedCount = 0
        for item in snoozed {
            do {
                try await userStateStore.unsnooze(canonicalID: item.canonicalID)
            } catch {
                failedCount += 1
                firstError = firstError ?? error
            }
        }

        if failedCount < snoozed.count {
            await onPostActionAdvance()
        }
        if let firstError {
            await reportLocalFailure(
                summary: "Waking snoozed tasks failed",
                message:
                    "Couldn't wake \(failedCount) of \(snoozed.count) snoozed tasks: \(firstError.localizedDescription)",
                action: "Local.unsnoozeAll"
            )
        }
    }

    // MARK: - Local Failures

    /// Surfaces a request that failed validation before reaching GitHub as a failed, non-retryable action.
    package func rejectInvalidRequest(summary: String, message: String, preservedDraft: String?) async {
        await reportLocalFailure(
            summary: summary,
            message: message,
            action: "Local.validation",
            isRetryable: false,
            preservedDraft: preservedDraft
        )
    }

    /// Surfaces a failure with no GitHub request behind it (local storage, Keychain, system I/O) as a failed action
    /// and an Activity Log error, so it is never silently dropped.
    package func reportLocalFailure(
        summary: String,
        message: String,
        action: String,
        category: ActivityCategory = .action,
        isRetryable: Bool = true,
        preservedDraft: String? = nil
    ) async {
        assertNotMainThread()
        await activityLogStore.append(
            ActivityEntry(
                timestamp: now(),
                category: category,
                summary: summary,
                endpointOrAction: action,
                outcome: .error,
                redactedDetails: message
            )
        )
        guard !isSubmitting else { return }
        await emit(
            .failed(ActionErrorDisplay(message: message, isRetryable: isRetryable), preservedDraft: preservedDraft))
    }

    // MARK: - Helpers

    private func emit(_ newState: ActionState) async {
        state = newState
        await observer(newState)
    }

    /// `webURL` links the Activity Log entry to the GitHub page the action touched.
    private func recordActionSuccess(
        summary: String,
        endpoint: String,
        start: ContinuousClock.Instant,
        webURL: URL?,
        primarySignalID: RankingSignalID?
    ) async {
        let elapsedMs = Self.elapsedMilliseconds(since: start)
        let current = now()
        if let signal = primarySignalID {
            try? await userStateStore.recordRankingDiagnostic(signalID: signal.rawValue, event: .acted, now: current)
        }
        await activityLogStore.append(
            ActivityEntry(
                timestamp: current,
                category: .action,
                summary: summary,
                endpointOrAction: endpoint,
                durationMilliseconds: elapsedMs,
                outcome: .ok,
                webURL: webURL
            )
        )
    }

    /// Best-effort follow-up after a task write action succeeds: marks the task's active
    /// notification thread as Done on GitHub and clears it from the local cache.
    private func markActiveNotificationDoneIfNeeded(for task: TaskItem, scope: WorkspaceScope) async {
        guard let threadID = task.notificationThreadID, !threadID.isEmpty else { return }
        let start = ContinuousClock.now
        let endpoint = "DELETE /notifications/threads/\(threadID)"
        do {
            try await actionClient.markNotificationDone(threadID: threadID)
            try? await cacheStore.applyOptimisticPatch(
                .markNotificationDone(canonicalID: task.canonicalID, scope: scope))
            try? await validatorStore.invalidate(scope: scope, sourceKind: .notifications)
            await recordActionSuccess(
                summary: "Marked notification done (\(task.canonicalID.rawValue))",
                endpoint: endpoint,
                start: start,
                webURL: task.url,
                primarySignalID: nil
            )
        } catch {
            let classified = await classifyMutationError(error, scope: scope)
            await activityLogStore.append(
                ActivityEntry(
                    timestamp: now(),
                    category: .action,
                    summary: "Mark notification done failed (\(task.canonicalID.rawValue))",
                    endpointOrAction: endpoint,
                    httpStatus: classified.httpStatus,
                    durationMilliseconds: Self.elapsedMilliseconds(since: start),
                    outcome: .warning,
                    redactedDetails: classified.message,
                    webURL: task.url
                )
            )
        }
    }

    private struct ClassifiedMutationError: Sendable {
        let httpStatus: Int?
        let message: String
        let actionLabel: String?
        let actionURL: URL?

        init(httpStatus: Int?, message: String, actionLabel: String? = nil, actionURL: URL? = nil) {
            self.httpStatus = httpStatus
            self.message = message
            self.actionLabel = actionLabel
            self.actionURL = actionURL
        }
    }

    private func classifyMutationError(_ error: any Error, scope: WorkspaceScope?) async -> ClassifiedMutationError {
        if let apiError = error as? GitHubAPIError {
            switch apiError {
            case .unauthorized(let msg):
                await onUnauthorized(.tokenExpiredOrRevoked)
                return ClassifiedMutationError(httpStatus: 401, message: "HTTP 401: \(msg)")
            case .ssoRequired(let org, let url):
                if let scope {
                    await onSSORequired(scope)
                }
                let resolvedOrg: String? =
                    org
                    ?? scope.flatMap {
                        if case .organization(let login) = $0 { return login }
                        return nil
                    }
                let suffix = resolvedOrg.map { " for \($0)" } ?? ""
                return ClassifiedMutationError(
                    httpStatus: 403,
                    message: "SAML SSO authorization is required\(suffix). Authorize your GitHub token and try again.",
                    actionLabel: url != nil ? "Authorize SSO" : nil,
                    actionURL: url
                )
            case .validationFailed(let msg, _):
                return ClassifiedMutationError(httpStatus: 422, message: "HTTP 422: \(msg)")
            case .forbidden(let msg, _):
                return ClassifiedMutationError(httpStatus: 403, message: "HTTP 403: \(msg)")
            case .rateLimited(_, let resetAt, _):
                let detail =
                    resetAt.map { "Resets at \($0.formatted(date: .omitted, time: .shortened))." }
                    ?? "Try again shortly."
                return ClassifiedMutationError(httpStatus: 429, message: "GitHub rate limit exceeded. \(detail)")
            case .serverError(409, let msg):
                // Only merges send an expected head SHA; GitHub answers 409 when the PR moved after confirmation.
                return ClassifiedMutationError(
                    httpStatus: 409,
                    message:
                        "HTTP 409: \(msg ?? "Head branch was modified"). The pull request changed after you opened it; "
                        + "close this and try again to merge the latest commits."
                )
            case .serverError(let code, let msg):
                return ClassifiedMutationError(
                    httpStatus: code, message: "HTTP \(code): \(msg ?? "GitHub server error")")
            default:
                return ClassifiedMutationError(httpStatus: nil, message: apiError.localizedDescription)
            }
        }
        return ClassifiedMutationError(httpStatus: nil, message: error.localizedDescription)
    }

    private func handleMutationFailure(
        _ error: any Error,
        scope: WorkspaceScope?,
        summary: String,
        endpoint: String,
        start: ContinuousClock.Instant,
        webURL: URL?,
        preservedDraft: String?
    ) async {
        let elapsedMs = Self.elapsedMilliseconds(since: start)
        let classified = await classifyMutationError(error, scope: scope)

        await activityLogStore.append(
            ActivityEntry(
                timestamp: now(),
                category: .action,
                summary: summary,
                endpointOrAction: endpoint,
                httpStatus: classified.httpStatus,
                durationMilliseconds: elapsedMs,
                outcome: .error,
                redactedDetails: classified.message,
                webURL: webURL
            )
        )
        await emit(
            .failed(
                ActionErrorDisplay(
                    message: classified.message,
                    isRetryable: true,
                    actionLabel: classified.actionLabel,
                    actionURL: classified.actionURL
                ),
                preservedDraft: preservedDraft
            )
        )
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let dur = start.duration(to: .now)
        return Int(dur.components.seconds * 1000) + Int(dur.components.attoseconds / 1_000_000_000_000_000)
    }
}
