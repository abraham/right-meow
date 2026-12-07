import Foundation
import Testing
import Domain
import GitHubAPI
import Storage
import TestSupport
import AppCore

private actor StubActionClient: GitHubActionProviding {
    var errorToThrow: (any Error)?
    private(set) var calls: [String] = []

    func setError(_ error: (any Error)?) {
        self.errorToThrow = error
    }

    func postComment(owner: String, repo: String, number: Int, body: String) async throws {
        calls.append("comment:\(number)")
        if let err = errorToThrow { throw err }
    }

    func updateIssueState(owner: String, repo: String, number: Int, state: IssueState, reason: IssueStateReason?) async throws {
        calls.append("issue:\(state.rawValue):\(number)")
        if let err = errorToThrow { throw err }
    }

    func updatePullRequestState(owner: String, repo: String, number: Int, state: PRState) async throws {
        calls.append("pr:\(state.rawValue):\(number)")
        if let err = errorToThrow { throw err }
    }

    func submitPullRequestReview(owner: String, repo: String, number: Int, event: ReviewEvent, body: String?) async throws {
        calls.append("review:\(event.rawValue):\(number)")
        if let err = errorToThrow { throw err }
    }

    func markNotificationRead(threadID: String) async throws {
        calls.append("read:\(threadID)")
        if let err = errorToThrow { throw err }
    }

    func assignIssueToCopilot(owner: String, repo: String, number: Int, assignment: CopilotIssueAssignment) async throws {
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

private actor StubCapabilitySyncClient: GitHubSyncProviding {
    let capability: RepoCapability
    private(set) var capabilityFetchCount = 0

    init(capability: RepoCapability) {
        self.capability = capability
    }

    func fetchWorkspaceWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkspaceWorkBatch { WorkspaceWorkBatch() }
    func fetchNotifications(validator: HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> { .notModified }
    func fetchCopilotTasks(scope: WorkspaceScope, validator: HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> { .notModified }
    func fetchFocusedPRDetails(owner: String, repo: String, number: Int, headSHA: String?) async throws -> FocusedPRDetails { FocusedPRDetails() }
    func fetchRecentComments(owner: String, repo: String, number: Int) async throws -> [TaskCommentSummary] { [] }
    func fetchRepoCopilotCapability(owner: String, repo: String) async throws -> RepoCapability {
        capabilityFetchCount += 1
        return capability
    }
    func fetchWorkspaceRepositories(scope: WorkspaceScope, validator: HTTPValidator?) async throws -> ConditionalResponse<[RepositorySummary]> { .notModified }
    func fetchRepoBranches(owner: String, repo: String, validator: HTTPValidator?) async throws -> ConditionalResponse<[String]> { .notModified }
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

    func snooze(canonicalID: TaskCanonicalID, scope: WorkspaceScope, title: String, until: Date, now: Date) async throws {
        if failingIDs.contains(canonicalID) { throw StoreWriteFailure() }
        try await base.snooze(canonicalID: canonicalID, scope: scope, title: title, until: until, now: now)
    }

    func unsnooze(canonicalID: TaskCanonicalID) async throws {
        if failingIDs.contains(canonicalID) { throw StoreWriteFailure() }
        try await base.unsnooze(canonicalID: canonicalID)
    }

    func recordRankingDiagnostic(signalID: String, event: DiagnosticEvent, now: Date) async throws {}
}

private actor AdvanceCounter {
    private(set) var count = 0
    func increment() { count += 1 }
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

    @Test("Failed PR review preserves draft text, mutates zero cache rows, and logs error; succeeding review patches cache and invalidates ETag")
    func prReviewFailurePreservesDraftAndSuccessPatchesCache() async throws {
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let actionClient = StubActionClient()
        let syncClient = StubCapabilitySyncClient(capability: RepoCapability(repoFullName: "acme-org/payments", copilotAvailable: true))
        let advances = AdvanceCounter()

        let pr = makePR()
        try await cacheDB.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .reviewRequested,
            items: [pr],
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
        await actionClient.setError(GitHubAPIError.validationFailed(message: "Pull request is already closed", details: []))
        await coordinator.submitPRReview(task: pr, scope: scope, event: .requestChanges, body: "Please cancel prior Task")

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
        let logs = try await userDB.recentEntries(filter: .actions, limit: 10)
        #expect(logs.count == 2)
    }

    @Test("Close/Reopen, Mark Read, Copilot delegation + suggestedActors caching, and Snooze/Unsnooze update stores cleanly")
    func closeReopenMarkReadCopilotAndSnooze() async throws {
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let actionClient = StubActionClient()
        let syncClient = StubCapabilitySyncClient(
            capability: RepoCapability(repoFullName: "acme-org/payments", copilotAvailable: false, defaultBranch: "main")
        )
        let advances = AdvanceCounter()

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

        // Mark Notification Read clears notificationThreadID while keeping issue alive (still has assigned_issue source).
        await coordinator.markNotificationRead(task: issue, scope: scope)
        let afterRead = try await cacheDB.loadWorkspaceSnapshot(scope: scope).items.first
        #expect(afterRead != nil)
        #expect(afterRead?.notificationThreadID == nil)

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

    @Test("Requests rejected before reaching GitHub surface as non-retryable failures, keep the draft, and log an error")
    func rejectedRequestSurfacesFailure() async throws {
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let advances = AdvanceCounter()
        let coordinator = ActionCoordinator(
            actionClient: StubActionClient(),
            syncClient: StubCapabilitySyncClient(capability: RepoCapability(repoFullName: "acme-org/payments", copilotAvailable: true)),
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
                == .failed(ActionErrorDisplay(message: "“payments” isn’t a valid repository.", isRetryable: false), preservedDraft: "Fix the webhook")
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
        let advances = AdvanceCounter()
        let coordinator = ActionCoordinator(
            actionClient: StubActionClient(),
            syncClient: StubCapabilitySyncClient(capability: RepoCapability(repoFullName: "acme-org/payments", copilotAvailable: true)),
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
}
