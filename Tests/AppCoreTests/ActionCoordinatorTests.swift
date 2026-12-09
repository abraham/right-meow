import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage
import TestSupport
import Testing

private actor StubActionClient: GitHubActionProviding {
    var errorToThrow: (any Error)?
    var approveWorkflowError: (any Error)?
    var markDoneError: (any Error)?
    private(set) var calls: [String] = []

    func setError(_ error: (any Error)?) {
        self.errorToThrow = error
    }

    func setApproveWorkflowError(_ error: (any Error)?) {
        self.approveWorkflowError = error
    }

    func setMarkDoneError(_ error: (any Error)?) {
        self.markDoneError = error
    }

    func clearCalls() {
        calls.removeAll()
    }

    func postComment(owner: String, repo: String, number: Int, body: String) async throws {
        calls.append("comment:\(number)")
        if let err = errorToThrow { throw err }
    }

    func updateIssueState(owner: String, repo: String, number: Int, state: IssueState, reason: IssueStateReason?)
        async throws
    {
        calls.append("issue:\(state.rawValue):\(number)")
        if let err = errorToThrow { throw err }
    }

    func updatePullRequestState(owner: String, repo: String, number: Int, state: PRState) async throws {
        calls.append("pr:\(state.rawValue):\(number)")
        if let err = errorToThrow { throw err }
    }

    func mergePullRequest(owner: String, repo: String, number: Int, method: MergeMethod, expectedHeadSHA: String)
        async throws
    {
        calls.append("merge:\(method):\(number):\(expectedHeadSHA)")
        if let err = errorToThrow { throw err }
    }

    func approveWorkflowRun(owner: String, repo: String, runID: Int) async throws {
        calls.append("approve-workflow:\(runID)")
        if let err = approveWorkflowError ?? errorToThrow { throw err }
    }

    func rerunWorkflowRun(owner: String, repo: String, runID: Int) async throws {
        calls.append("rerun-workflow:\(runID)")
        if let err = errorToThrow { throw err }
    }

    func submitPullRequestReview(owner: String, repo: String, number: Int, event: ReviewEvent, body: String?)
        async throws
    {
        calls.append("review:\(event):\(number)")
        if let err = errorToThrow { throw err }
    }

    func markNotificationDone(threadID: String) async throws {
        calls.append("done:\(threadID)")
        if let err = markDoneError ?? errorToThrow { throw err }
    }

    func assignIssueToCopilot(owner: String, repo: String, number: Int, assignment: CopilotIssueAssignment) async throws
    {
        calls.append("copilot-assign:\(number)")
        if let err = errorToThrow { throw err }
    }

    func startCopilotTask(owner: String, repo: String, request: StartCopilotTaskRequest) async throws -> TaskItem {
        calls.append("copilot-start:\(owner)/\(repo)")
        if let err = errorToThrow { throw err }
        return TaskItem(
            canonicalID: TaskCanonicalID("copilot:new-task"),
            repoOwner: owner,
            repoName: repo,
            kind: .copilotSession,
            title: request.prompt,
            url: URL(string: "https://github.com/\(owner)/\(repo)/copilot/tasks/new-task")!,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.copilotAgentTask(taskID: "new-task")],
            updatedAt: Date(),
            copilotState: .queued
        )
    }
}

private struct StoreWriteFailure: Error, LocalizedError {
    var errorDescription: String? { "disk I/O error" }
}

/// In-memory user state that fails snooze/unsnooze writes for selected tasks.
private actor PartiallyFailingUserStateStore: UserStateStore {
    private let base = InMemoryUserStateStore()
    private let failingIDs: Set<TaskCanonicalID>

    init(failingIDs: Set<TaskCanonicalID>) {
        self.failingIDs = failingIDs
    }

    func seedSnooze(_ id: TaskCanonicalID, scope: WorkspaceScope, until: Date, now: Date) async throws {
        try await base.snooze(canonicalID: id, scope: scope, title: id.rawValue, until: until, now: now)
    }

    func activeSnoozes(scope: WorkspaceScope, now: Date) async throws -> [SnoozedTask] {
        try await base.activeSnoozes(scope: scope, now: now)
    }

    func allActiveSnoozes(now: Date) async throws -> [SnoozedTask] {
        try await base.allActiveSnoozes(now: now)
    }

    func recentlyExpiredSnoozes(scope: WorkspaceScope, within window: TimeInterval, now: Date) async throws
        -> [SnoozedTask]
    {
        try await base.recentlyExpiredSnoozes(scope: scope, within: window, now: now)
    }

    func snooze(canonicalID: TaskCanonicalID, scope: WorkspaceScope, title: String, until: Date, now: Date) async throws
    {
        if failingIDs.contains(canonicalID) { throw StoreWriteFailure() }
        try await base.snooze(canonicalID: canonicalID, scope: scope, title: title, until: until, now: now)
    }

    func unsnooze(canonicalID: TaskCanonicalID) async throws {
        if failingIDs.contains(canonicalID) { throw StoreWriteFailure() }
        try await base.unsnooze(canonicalID: canonicalID)
    }

    func recordRankingDiagnostic(signalID: String, event: DiagnosticEvent, now: Date) async throws {}

    func rankingDiagnostics() async throws -> [RankingDiagnosticRecord] { [] }
}

@Suite("ActionCoordinator Tests")
struct ActionCoordinatorTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let scope = WorkspaceScope.organization(login: "acme-org")

    private func makeIssue(number: Int = 884, threadID: String? = "t-884") -> TaskItem {
        TaskItem(
            canonicalID: TaskCanonicalID("issue:acme-org/payments#\(number)"),
            repoOwner: "acme-org",
            repoName: "payments",
            kind: .issue,
            number: number,
            title: "Webhook 0-byte payload",
            url: URL(string: "https://github.com/acme-org/payments/issues/\(number)")!,
            authorLogin: "sara",
            sources: [.assignedIssue, .unreadNotification(reason: .mention)],
            isOpen: true,
            updatedAt: now,
            notificationThreadID: threadID
        )
    }

    private func makePR(number: Int = 418) -> TaskItem {
        TaskItem(
            canonicalID: TaskCanonicalID("pr:acme-org/payments#\(number)"),
            repoOwner: "acme-org",
            repoName: "payments",
            kind: .pullRequest,
            number: number,
            title: "Fix race",
            url: URL(string: "https://github.com/acme-org/payments/pull/\(number)")!,
            authorLogin: "sara",
            sources: [.reviewRequestedDirectly],
            isOpen: true,
            updatedAt: now,
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .known(.clean),
                checksState: .known(.passing),
                reviewDecision: .known(.reviewRequired),
                hasUnresolvedReviewThreads: .known(false)
            )
        )
    }

    @Test(
        "Failed PR review preserves draft text, mutates zero cache rows, and logs error; succeeding review patches cache and invalidates ETag"
    )
    func prReviewFailurePreservesDraftAndSuccessPatchesCache() async throws {
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let actionClient = StubActionClient()
        let syncClient = StubGitHubSyncClient(capabilityHandler: { _, _ in
            RepoCapability(repoFullName: "acme-org/payments", copilotAvailable: true)
        })
        let advances = CallCounter()

        let pr = makePR()
        try await cacheDB.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .reviewRequested,
            items: [pr],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
        )
        // Also seed a surviving slice so we verify reviewDecision patching after the reviewRequested slice is removed.
        let assignedCopy = TaskItem(
            canonicalID: pr.canonicalID,
            repoOwner: pr.repoOwner,
            repoName: pr.repoName,
            kind: pr.kind,
            number: pr.number,
            title: pr.title,
            url: pr.url,
            authorLogin: pr.authorLogin,
            sources: [.assignedPR],
            isOpen: pr.isOpen,
            updatedAt: pr.updatedAt,
            prHealth: pr.prHealth
        )
        try await cacheDB.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .assignedPR,
            items: [assignedCopy],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
        )
        try await cacheDB.upsert(
            HTTPValidatorRecord(
                cacheKey: "org:acme-org|review_requested",
                scopeKey: scope.scopeKey,
                sourceKind: .reviewRequested,
                requestFingerprint: "GraphQL",
                etag: "\"rev-1\"",
                fetchedAt: now,
                nextEligibleAt: now.addingTimeInterval(60)
            )
        )

        let coordinator = ActionCoordinator(
            actionClient: actionClient,
            syncClient: syncClient,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            activityLogStore: userDB,
            onPostActionAdvance: { await advances.increment() },
            now: { self.now }
        )

        // 1. Failing 422 preserves draft and leaves validator + cache untouched!
        await actionClient.setError(
            GitHubAPIError.validationFailed(message: "Pull request is already closed", details: []))
        await coordinator.submitPRReview(
            task: pr, scope: scope, event: .requestChanges, body: "Please cancel prior Task")

        if case .failed(let err, let draft) = await coordinator.currentState() {
            #expect(err.message.contains("422"))
            #expect(draft == "Please cancel prior Task")
        } else {
            Issue.record("Expected .failed with preservedDraft")
        }
        #expect(try await cacheDB.validator(for: "org:acme-org|review_requested") != nil)
        #expect(await advances.count == 0)

        // 2. Retry succeeds -> patches PRHealth.reviewDecision, invalidates ETag, advances queue, logs action!
        await actionClient.setError(nil)
        await coordinator.submitPRReview(task: pr, scope: scope, event: .approve, body: "Looks great!")

        if case .succeeded = await coordinator.currentState() {
            #expect(true)
        } else {
            Issue.record("Expected .succeeded")
        }
        #expect(try await cacheDB.validator(for: "org:acme-org|review_requested") == nil)
        #expect(await advances.count == 1)
        let patched = try await cacheDB.loadWorkspaceSnapshot(scope: scope).items.first
        #expect(patched?.prHealth?.reviewDecision == .known(.approved))
        #expect(patched?.sources == [.assignedPR])
        let logs = try await userDB.recentEntries(filter: .actions, limit: 10)
        #expect(logs.count == 2)
    }

    @Test(
        "Close/Reopen, Mark Done, Copilot delegation + suggestedActors caching, and Snooze/Unsnooze update stores cleanly"
    )
    func closeReopenMarkDoneCopilotAndSnooze() async throws {
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let actionClient = StubActionClient()
        let syncClient = StubGitHubSyncClient(capabilityHandler: { _, _ in
            RepoCapability(repoFullName: "acme-org/payments", copilotAvailable: false, defaultBranch: "main")
        })
        let advances = CallCounter()

        let issue = makeIssue()
        try await cacheDB.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .assignedIssue,
            items: [issue],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
        )
        try await cacheDB.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .notifications,
            items: [issue],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
        )

        let coordinator = ActionCoordinator(
            actionClient: actionClient,
            syncClient: syncClient,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            activityLogStore: userDB,
            onPostActionAdvance: { await advances.increment() },
            now: { self.now }
        )

        // Close -> isOpen == false; Undo/Reopen -> isOpen == true!
        await coordinator.closeOrReopen(task: issue, scope: scope, isClosing: true, issueReason: .completed)
        #expect(try await cacheDB.loadWorkspaceSnapshot(scope: scope).items.first?.isOpen == false)

        await coordinator.closeOrReopen(task: issue, scope: scope, isClosing: false, issueReason: nil)
        #expect(try await cacheDB.loadWorkspaceSnapshot(scope: scope).items.first?.isOpen == true)

        // Mark Notification Done clears notificationThreadID while keeping issue alive (still has assigned_issue source).
        await coordinator.markNotificationDone(task: issue, scope: scope)
        let afterDone = try await cacheDB.loadWorkspaceSnapshot(scope: scope).items.first
        #expect(afterDone != nil)
        #expect(afterDone?.notificationThreadID == nil)

        // Copilot availability probe caches suggestedActors result (2nd call hits cache!).
        let cap1 = try await coordinator.prepareCopilotDelegation(owner: "acme-org", repo: "payments")
        let cap2 = try await coordinator.prepareCopilotDelegation(owner: "acme-org", repo: "payments")
        #expect(cap1.copilotAvailable == false)
        #expect(cap2 == cap1)
        #expect(await syncClient.capabilityFetchCount == 1)

        // Assign to Copilot patches copilotState = .queued!
        await coordinator.assignIssueToCopilot(
            task: issue,
            scope: scope,
            assignment: CopilotIssueAssignment(targetRepo: "acme-org/payments", baseBranch: "main")
        )
        #expect(try await cacheDB.loadWorkspaceSnapshot(scope: scope).items.first?.copilotState == .queued)

        // Local Snooze & Unsnooze
        await coordinator.snooze(task: issue, scope: scope, until: now.addingTimeInterval(3600))
        #expect(try await userDB.activeSnoozes(scope: scope, now: now).count == 1)
        await coordinator.unsnooze(canonicalID: issue.canonicalID)
        #expect(try await userDB.activeSnoozes(scope: scope, now: now).isEmpty)
    }

    @Test(
        "Requests rejected before reaching GitHub surface as non-retryable failures, keep the draft, and log an error")
    func rejectedRequestSurfacesFailure() async throws {
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let advances = CallCounter()
        let coordinator = ActionCoordinator(
            actionClient: StubActionClient(),
            syncClient: StubGitHubSyncClient(capabilityHandler: { _, _ in
                RepoCapability(repoFullName: "acme-org/payments", copilotAvailable: true)
            }),
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            activityLogStore: userDB,
            onPostActionAdvance: { await advances.increment() },
            now: { self.now }
        )

        await coordinator.rejectInvalidRequest(
            summary: "Starting Copilot task failed",
            message: "“payments” isn’t a valid repository.",
            preservedDraft: "Fix the webhook"
        )

        #expect(
            await coordinator.currentState()
                == .failed(
                    ActionErrorDisplay(message: "“payments” isn’t a valid repository.", isRetryable: false),
                    preservedDraft: "Fix the webhook")
        )
        #expect(await advances.count == 0)
        let entry = try #require(try await userDB.recentEntries(filter: .errors, limit: 10).first)
        #expect(entry.summary == "Starting Copilot task failed")
        #expect(entry.endpointOrAction == "Local.validation")
    }

    @Test("Failed snooze and partially failed Wake All report errors instead of logging success")
    func snoozeWriteFailuresAreReported() async throws {
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let logDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let issue = makeIssue()
        let otherID = TaskCanonicalID("issue:acme-org/payments#900")
        let userState = PartiallyFailingUserStateStore(failingIDs: [issue.canonicalID])
        let advances = CallCounter()
        let coordinator = ActionCoordinator(
            actionClient: StubActionClient(),
            syncClient: StubGitHubSyncClient(capabilityHandler: { _, _ in
                RepoCapability(repoFullName: "acme-org/payments", copilotAvailable: true)
            }),
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userState,
            activityLogStore: logDB,
            onPostActionAdvance: { await advances.increment() },
            now: { self.now }
        )

        await coordinator.snooze(task: issue, scope: scope, until: now.addingTimeInterval(3_600))
        guard case .failed(let snoozeError, _) = await coordinator.currentState() else {
            Issue.record("Expected snooze failure to surface as .failed")
            return
        }
        #expect(snoozeError.message.contains("Couldn't snooze"))
        #expect(await advances.count == 0)
        let logged = try await logDB.recentEntries(filter: .all, limit: 10)
        #expect(logged.contains { $0.endpointOrAction == "Local.snooze" && $0.outcome == .error })
        #expect(!logged.contains { $0.endpointOrAction == "Local.snooze" && $0.outcome == .ok })

        await coordinator.resetToIdle()
        try await userState.seedSnooze(issue.canonicalID, scope: scope, until: now.addingTimeInterval(3_600), now: now)
        try await userState.seedSnooze(otherID, scope: scope, until: now.addingTimeInterval(3_600), now: now)
        await coordinator.unsnoozeAll()

        guard case .failed(let wakeError, _) = await coordinator.currentState() else {
            Issue.record("Expected partial Wake All failure to surface as .failed")
            return
        }
        #expect(wakeError.message.contains("Couldn't wake 1 of 2"))
        #expect(await advances.count == 1)
        #expect(try await userState.allActiveSnoozes(now: now).map(\.canonicalID) == [issue.canonicalID])
    }

    @Test(
        "Handling a task with an active notification marks the thread done on GitHub, clears cache and global validator, and logs warning without failing the primary action on follow-up error"
    )
    func handlingTaskWithActiveNotificationMarksDone() async throws {
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let actionClient = StubActionClient()
        let syncClient = StubGitHubSyncClient(capabilityHandler: { _, _ in
            RepoCapability(repoFullName: "acme-org/payments", copilotAvailable: true)
        })
        let advances = CallCounter()
        let coordinator = ActionCoordinator(
            actionClient: actionClient,
            syncClient: syncClient,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            activityLogStore: userDB,
            onPostActionAdvance: { await advances.increment() },
            now: { self.now }
        )

        func seedIssueAndValidator(number: Int, threadID: String) async throws -> TaskItem {
            let item = makeIssue(number: number, threadID: threadID)
            try await cacheDB.applySourceSync(
                accountLogin: "abraham",
                scope: scope,
                sourceKind: .assignedIssue,
                items: [item],
                syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
            )
            try await cacheDB.applySourceSync(
                accountLogin: "abraham",
                scope: scope,
                sourceKind: .notifications,
                items: [item],
                syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
            )
            try await cacheDB.upsert(
                HTTPValidatorRecord(
                    cacheKey: "global|notifications",
                    scopeKey: "global",
                    sourceKind: .notifications,
                    requestFingerprint: "GET /notifications",
                    etag: "\"notif-etag\"",
                    fetchedAt: now,
                    nextEligibleAt: now.addingTimeInterval(60)
                )
            )
            return item
        }

        // 1. Commenting on an issue with an active notification marks it done and clears the global validator.
        let commented = try await seedIssueAndValidator(number: 101, threadID: "t-101")
        await coordinator.postComment(task: commented, scope: scope, body: "On it!")
        #expect(await actionClient.calls == ["comment:101", "done:t-101"])
        let afterComment = try await cacheDB.loadWorkspaceSnapshot(scope: scope).items.first {
            $0.canonicalID == commented.canonicalID
        }
        #expect(afterComment?.notificationThreadID == nil)
        #expect(try await cacheDB.validator(for: "global|notifications") == nil)

        // 2. Submitting a PR review with an active notification marks it done.
        await actionClient.clearCalls()
        let prWithNotif = TaskItem(
            canonicalID: TaskCanonicalID("pr:acme-org/payments#418"),
            repoOwner: "acme-org",
            repoName: "payments",
            kind: .pullRequest,
            number: 418,
            title: "Fix race",
            url: URL(string: "https://github.com/acme-org/payments/pull/418")!,
            authorLogin: "sara",
            sources: [.reviewRequestedDirectly, .unreadNotification(reason: .reviewRequested)],
            isOpen: true,
            updatedAt: now,
            notificationThreadID: "t-418"
        )
        try await cacheDB.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .reviewRequested,
            items: [prWithNotif],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
        )
        try await cacheDB.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .notifications,
            items: [prWithNotif],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
        )
        await coordinator.submitPRReview(task: prWithNotif, scope: scope, event: .approve, body: "LGTM")
        #expect(await actionClient.calls == ["review:approve:418", "done:t-418"])
        let afterReview = try await cacheDB.loadWorkspaceSnapshot(scope: scope).items.first {
            $0.canonicalID == prWithNotif.canonicalID
        }
        #expect(afterReview == nil)  // Both reviewRequested and notifications slices cleared -> removed cleanly.

        // 3. Assigning to Copilot marks the active notification done.
        await actionClient.clearCalls()
        let copilotIssue = try await seedIssueAndValidator(number: 102, threadID: "t-102")
        await coordinator.assignIssueToCopilot(
            task: copilotIssue,
            scope: scope,
            assignment: CopilotIssueAssignment(targetRepo: "acme-org/payments", baseBranch: "main")
        )
        #expect(await actionClient.calls == ["copilot-assign:102", "done:t-102"])

        // 4. Closing an issue marks the notification done; snooze does NOT touch GitHub notifications.
        await actionClient.clearCalls()
        let closeIssue = try await seedIssueAndValidator(number: 103, threadID: "t-103")
        await coordinator.snooze(task: closeIssue, scope: scope, until: now.addingTimeInterval(3_600))
        #expect(await actionClient.calls.isEmpty)
        await coordinator.closeOrReopen(task: closeIssue, scope: scope, isClosing: true, issueReason: .completed)
        #expect(await actionClient.calls == ["issue:closed:103", "done:t-103"])

        // 5. If marking done fails after the primary action succeeded, the primary action still succeeds
        //    and a warning is recorded in the Activity Log while keeping notificationThreadID intact.
        await actionClient.clearCalls()
        await actionClient.setMarkDoneError(GitHubAPIError.serverError(statusCode: 503, message: "Unavailable"))
        let warnIssue = try await seedIssueAndValidator(number: 104, threadID: "t-104")
        await coordinator.postComment(task: warnIssue, scope: scope, body: "Posted anyway")
        if case .succeeded = await coordinator.currentState() {
            #expect(true)
        } else {
            Issue.record("Primary action should remain .succeeded when follow-up mark-done fails")
        }
        let afterWarn = try await cacheDB.loadWorkspaceSnapshot(scope: scope).items.first {
            $0.canonicalID == warnIssue.canonicalID
        }
        #expect(afterWarn?.notificationThreadID == "t-104")
        let errors = try await userDB.recentEntries(filter: .errors, limit: 10)
        #expect(
            errors.contains { $0.endpointOrAction == "DELETE /notifications/threads/t-104" && $0.outcome == .warning })
    }

    @Test("Copilot branches survive branch expiry: 304 reuses the stored list, and 304 with nothing stored refetches")
    func copilotBranchRevalidation() async throws {
        let clock = TestClock(now)
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let syncClient = StubGitHubSyncClient(
            capabilityHandler: { owner, repo in
                RepoCapability(repoFullName: "\(owner)/\(repo)".lowercased(), copilotAvailable: true)
            },
            branchesHandler: { _, repo, validator in
                if repo == "legacy" {
                    return validator == nil ? .modified(["trunk"], validator: nil) : .notModified
                }
                if validator?.etag == "b1" {
                    return .notModified
                }
                let etag = HTTPValidator(
                    cacheKey: "branches", etag: "b1", fetchedAt: clock.now(), nextEligibleAt: clock.now())
                return .modified(["main", "release"], validator: etag)
            }
        )
        let coordinator = ActionCoordinator(
            actionClient: StubActionClient(),
            syncClient: syncClient,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            activityLogStore: userDB,
            now: clock.now
        )

        let first = try await coordinator.prepareCopilotDelegation(owner: "acme-org", repo: "payments")
        #expect(first.branches == ["main", "release"])

        // Branches (1 h) have expired; the capability (24 h) is still cached.
        clock.advance(by: 7_200)
        let second = try await coordinator.prepareCopilotDelegation(owner: "acme-org", repo: "payments")
        #expect(second.branches == ["main", "release"])
        #expect(await syncClient.capabilityFetchCount == 1)
        #expect(await syncClient.branchesFetchCount == 2)

        // A validator stored without a branch list (older builds) must not leave the list empty.
        try await cacheDB.upsert(
            HTTPValidatorRecord(
                cacheKey: "acme-org/legacy|branches",
                scopeKey: "acme-org/legacy",
                sourceKind: .repoBranches,
                requestFingerprint: "GET /repos/acme-org/legacy/branches",
                etag: "old",
                fetchedAt: clock.now(),
                nextEligibleAt: clock.now()
            )
        )
        let legacy = try await coordinator.prepareCopilotDelegation(owner: "acme-org", repo: "legacy")
        #expect(legacy.branches == ["trunk"])
    }

    @Test(
        "Merging closes the PR in the cache, logs success, and advances; a moved head (409) fails with a clear message")
    func mergePullRequestSuccessAndStaleHead() async throws {
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let actionClient = StubActionClient()
        let advances = CallCounter()
        let pr = makePR()
        try await cacheDB.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .reviewRequested,
            items: [pr],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
        )
        let coordinator = ActionCoordinator(
            actionClient: actionClient,
            syncClient: StubGitHubSyncClient(),
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            activityLogStore: userDB,
            onPostActionAdvance: { await advances.increment() },
            now: { self.now }
        )

        await actionClient.setError(GitHubAPIError.serverError(statusCode: 409, message: "Head branch was modified."))
        await coordinator.mergePullRequest(task: pr, scope: scope, method: .squash, expectedHeadSHA: "stale")
        guard case .failed(let error, _) = await coordinator.currentState() else {
            Issue.record("Expected .failed, got \(await coordinator.currentState())")
            return
        }
        #expect(error.message.contains("changed after you opened it"))
        #expect(try await cacheDB.loadWorkspaceSnapshot(scope: scope).items.first?.isOpen == true)
        #expect(await advances.count == 0)

        await actionClient.setError(nil)
        await coordinator.mergePullRequest(task: pr, scope: scope, method: .squash, expectedHeadSHA: "abc123")
        #expect(await actionClient.calls.last == "merge:squash:418:abc123")
        #expect(await coordinator.currentState() == .succeeded(SuccessFeedback(message: "Merged #418")))
        #expect(try await cacheDB.loadWorkspaceSnapshot(scope: scope).items.first?.isOpen == false)
        #expect(await advances.count == 1)
        let entries = try await userDB.recentEntries(filter: .actions, limit: 10)
        #expect(entries.contains { $0.summary == "Merged PR #418" && $0.outcome == .ok && $0.webURL == pr.url })
    }

    @Test(
        "Approving workflows approves fork runs via /approve, falls back to /rerun on same-repo Copilot 403, clears cache, and advances"
    )
    func approveWorkflowsForkAndCopilotFallback() async throws {
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let actionClient = StubActionClient()
        let advances = CallCounter()
        let pr = TaskItem(
            canonicalID: TaskCanonicalID("pr:acme-org/payments#418"),
            repoOwner: "acme-org",
            repoName: "payments",
            kind: .pullRequest,
            number: 418,
            title: "Copilot fix",
            url: URL(string: "https://github.com/acme-org/payments/pull/418")!,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.reviewRequestedDirectly],
            isOpen: true,
            updatedAt: now,
            prHealth: PRHealth(
                isDraft: true,
                mergeableState: .known(.clean),
                checksState: .unknown(reason: "no_checks"),
                reviewDecision: .unknown(reason: "none"),
                hasUnresolvedReviewThreads: .known(false),
                workflowsAwaitingApprovalCount: 2
            )
        )
        try await cacheDB.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .reviewRequested,
            items: [pr],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
        )

        // 1. Fork PR approves each pending run via /approve.
        let forkCoordinator = ActionCoordinator(
            actionClient: actionClient,
            syncClient: StubGitHubSyncClient(pendingWorkflowsHandler: { _, _, _ in
                PullRequestPendingWorkflows(isCrossRepository: true, headSHA: "sha-1", runIDs: [101, 102])
            }),
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            activityLogStore: userDB,
            onPostActionAdvance: { await advances.increment() },
            now: { self.now }
        )
        await forkCoordinator.approveWorkflows(task: pr, scope: scope)
        #expect(await actionClient.calls == ["approve-workflow:101", "approve-workflow:102"])
        #expect(
            await forkCoordinator.currentState() == .succeeded(SuccessFeedback(message: "Approved 2 workflows on #418"))
        )
        let cachedAfterFork = try #require(try await cacheDB.loadWorkspaceSnapshot(scope: scope).items.first)
        #expect(cachedAfterFork.prHealth?.workflowsAwaitingApprovalCount == 0)
        #expect(cachedAfterFork.prHealth?.checksState == .known(.pending))
        #expect(await advances.count == 1)

        // 2. Same-repo Copilot PR falls back to /rerun when /approve returns 403.
        await actionClient.clearCalls()
        await actionClient.setApproveWorkflowError(
            GitHubAPIError.forbidden(message: "This workflow run is not waiting for approval", missingScope: nil)
        )
        let copilotCoordinator = ActionCoordinator(
            actionClient: actionClient,
            syncClient: StubGitHubSyncClient(pendingWorkflowsHandler: { _, _, _ in
                PullRequestPendingWorkflows(isCrossRepository: false, headSHA: "sha-2", runIDs: [201])
            }),
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            activityLogStore: userDB,
            onPostActionAdvance: { await advances.increment() },
            now: { self.now }
        )
        await copilotCoordinator.approveWorkflows(task: pr, scope: scope)
        #expect(await actionClient.calls == ["approve-workflow:201", "rerun-workflow:201"])
        #expect(
            await copilotCoordinator.currentState() == .succeeded(SuccessFeedback(message: "Approved workflow on #418"))
        )
        #expect(await advances.count == 2)

        // 3. Fork PR 403 does NOT fall back to /rerun and surfaces .failed.
        await actionClient.clearCalls()
        await forkCoordinator.resetToIdle()
        await forkCoordinator.approveWorkflows(task: pr, scope: scope)
        #expect(await actionClient.calls == ["approve-workflow:101"])
        guard case .failed = await forkCoordinator.currentState() else {
            Issue.record("Expected .failed when fork /approve returns 403")
            return
        }
        #expect(await advances.count == 2)
    }

    @Test(
        "ActionCoordinator handles .ssoRequired with Authorize SSO actionURL, org name, and onSSORequired callback, and uses localizedDescription for other errors"
    )
    func ssoRequiredAndLocalizedDescriptionOnMutations() async throws {
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let actionClient = StubActionClient()

        actor SSOScopeRecorder {
            private(set) var scopes: [WorkspaceScope] = []
            func record(_ scope: WorkspaceScope) { scopes.append(scope) }
        }
        let ssoRecorder = SSOScopeRecorder()

        let coordinator = ActionCoordinator(
            actionClient: actionClient,
            syncClient: StubGitHubSyncClient(),
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            activityLogStore: userDB,
            onSSORequired: { await ssoRecorder.record($0) },
            now: { self.now }
        )

        let ssoURL = URL(string: "https://github.com/orgs/acme-org/sso?authorization_request=req-1")!
        await actionClient.setError(GitHubAPIError.ssoRequired(organization: nil, authorizationURL: ssoURL))

        let issue = makeIssue(number: 88)
        await coordinator.postComment(task: issue, scope: scope, body: "Preserve my draft")

        guard case .failed(let ssoError, let draft) = await coordinator.currentState() else {
            Issue.record("Expected .failed on SSO error")
            return
        }
        #expect(draft == "Preserve my draft")
        #expect(ssoError.message.contains("acme-org"))
        #expect(ssoError.actionLabel == "Authorize SSO")
        #expect(ssoError.actionURL == ssoURL)
        #expect(await ssoRecorder.scopes == [scope])

        // Non-explicitly-matched API error uses localizedDescription instead of raw Swift enum syntax.
        await coordinator.resetToIdle()
        await actionClient.setError(GitHubAPIError.network(code: -1001, message: "The request timed out."))
        await coordinator.postComment(task: issue, scope: scope, body: "Retry draft")
        guard case .failed(let netError, let netDraft) = await coordinator.currentState() else {
            Issue.record("Expected .failed on network error")
            return
        }
        #expect(netDraft == "Retry draft")
        #expect(netError.message == "The request timed out.")
        #expect(!netError.message.contains("network(code:"))
        #expect(netError.actionURL == nil)
    }
}
