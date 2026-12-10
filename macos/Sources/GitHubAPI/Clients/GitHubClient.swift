package import Domain
package import Foundation

/// Unified facade delegating Auth, Sync, and Action protocols to specialized internal clients.
package actor GitHubClient: GitHubAuthProviding, GitHubSyncProviding, GitHubActionProviding {
    private let authClient: GitHubAuthClient
    private let syncClient: GitHubSyncClient
    private let actionClient: GitHubActionClient

    package init(
        transport: any HTTPTransport,
        clientID: String,
        tokenProvider: @escaping GitHubRequestExecutor.TokenProvider = { nil },
        rateLimitTracker: RateLimitTracker = RateLimitTracker(),
        traceHandler: @escaping @Sendable (APITraceEvent) async -> Void = { _ in }
    ) {
        self.authClient = GitHubAuthClient(
            transport: transport,
            clientID: clientID,
            traceHandler: traceHandler
        )
        let executor = GitHubRequestExecutor(
            transport: transport,
            rateLimitTracker: rateLimitTracker,
            tokenProvider: tokenProvider,
            traceHandler: traceHandler
        )
        self.syncClient = GitHubSyncClient(executor: executor)
        self.actionClient = GitHubActionClient(executor: executor)
    }

    package func requestDeviceCode(scopes: [String] = GitHubAuthClient.defaultRequestedScopes) async throws
        -> DeviceCodeChallenge
    {
        try await authClient.requestDeviceCode(scopes: scopes)
    }

    package func pollDeviceTokenOnce(deviceCode: String) async throws -> DeviceTokenPollResult {
        try await authClient.pollDeviceTokenOnce(deviceCode: deviceCode)
    }

    package func fetchAuthenticatedUser(token: String) async throws -> AuthenticatedUserResult {
        try await authClient.fetchAuthenticatedUser(token: token)
    }

    package func fetchOrganizations(token: String) async throws -> [WorkspaceSummary] {
        try await authClient.fetchOrganizations(token: token)
    }

    package func fetchWorkspaceWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkspaceWorkBatch
    {
        try await syncClient.fetchWorkspaceWork(scope: scope, currentUserLogin: currentUserLogin)
    }

    package func discoverWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkDiscovery {
        try await syncClient.discoverWork(scope: scope, currentUserLogin: currentUserLogin)
    }

    package func hydrateWork(
        _ requests: [WorkHydrationRequest],
        currentUserLogin: String,
        onBatch: @escaping @Sendable (WorkHydrationBatch) async -> Void
    ) async throws -> WorkHydrationResult {
        try await syncClient.hydrateWork(requests, currentUserLogin: currentUserLogin, onBatch: onBatch)
    }

    package func fetchPullRequest(owner: String, repo: String, number: Int, currentUserLogin: String) async throws
        -> TaskItem?
    {
        try await syncClient.fetchPullRequest(
            owner: owner, repo: repo, number: number, currentUserLogin: currentUserLogin)
    }

    package func fetchNotifications(validator: HTTPValidator?) async throws -> ConditionalResponse<
        PaginatedItems<TaskItem>
    > {
        try await syncClient.fetchNotifications(validator: validator)
    }

    package func fetchCopilotTasks(scope: WorkspaceScope, validator: HTTPValidator?) async throws
        -> ConditionalResponse<PaginatedItems<TaskItem>>
    {
        try await syncClient.fetchCopilotTasks(scope: scope, validator: validator)
    }

    package func fetchFocusedPRDetails(owner: String, repo: String, number: Int, headSHA: String?) async throws
        -> FocusedPRDetails
    {
        try await syncClient.fetchFocusedPRDetails(owner: owner, repo: repo, number: number, headSHA: headSHA)
    }

    package func fetchFocusedTaskActors(task: TaskItem, currentUserLogin: String) async throws -> FocusedTaskActors {
        try await syncClient.fetchFocusedTaskActors(task: task, currentUserLogin: currentUserLogin)
    }

    package func fetchAvatarData(url: URL) async throws -> Data {
        try await syncClient.fetchAvatarData(url: url)
    }

    package func fetchRecentComments(owner: String, repo: String, number: Int) async throws -> [TaskCommentSummary] {
        try await syncClient.fetchRecentComments(owner: owner, repo: repo, number: number)
    }

    package func fetchRepoCopilotCapability(owner: String, repo: String) async throws -> RepoCapability {
        try await syncClient.fetchRepoCopilotCapability(owner: owner, repo: repo)
    }

    package func fetchPullRequestMergeOptions(owner: String, repo: String, number: Int) async throws
        -> PullRequestMergeOptions
    {
        try await syncClient.fetchPullRequestMergeOptions(owner: owner, repo: repo, number: number)
    }

    package func fetchPullRequestPendingWorkflows(owner: String, repo: String, number: Int) async throws
        -> PullRequestPendingWorkflows
    {
        try await syncClient.fetchPullRequestPendingWorkflows(owner: owner, repo: repo, number: number)
    }

    package func fetchWorkspaceRepositories(
        scope: WorkspaceScope,
        validator: HTTPValidator?
    ) async throws -> ConditionalResponse<[RepositorySummary]> {
        try await syncClient.fetchWorkspaceRepositories(scope: scope, validator: validator)
    }

    package func fetchRepoBranches(
        owner: String,
        repo: String,
        validator: HTTPValidator?
    ) async throws -> ConditionalResponse<[String]> {
        try await syncClient.fetchRepoBranches(owner: owner, repo: repo, validator: validator)
    }

    package func postComment(owner: String, repo: String, number: Int, body: String) async throws {
        try await actionClient.postComment(owner: owner, repo: repo, number: number, body: body)
    }

    package func updateIssueState(
        owner: String, repo: String, number: Int, state: IssueState, reason: IssueStateReason?
    ) async throws {
        try await actionClient.updateIssueState(owner: owner, repo: repo, number: number, state: state, reason: reason)
    }

    package func updatePullRequestState(owner: String, repo: String, number: Int, state: PRState) async throws {
        try await actionClient.updatePullRequestState(owner: owner, repo: repo, number: number, state: state)
    }

    package func mergePullRequest(
        owner: String,
        repo: String,
        number: Int,
        method: MergeMethod,
        expectedHeadSHA: String
    ) async throws {
        try await actionClient.mergePullRequest(
            owner: owner, repo: repo, number: number, method: method, expectedHeadSHA: expectedHeadSHA)
    }

    package func approveWorkflowRun(owner: String, repo: String, runID: Int) async throws {
        try await actionClient.approveWorkflowRun(owner: owner, repo: repo, runID: runID)
    }

    package func rerunWorkflowRun(owner: String, repo: String, runID: Int) async throws {
        try await actionClient.rerunWorkflowRun(owner: owner, repo: repo, runID: runID)
    }

    package func submitPullRequestReview(owner: String, repo: String, number: Int, event: ReviewEvent, body: String?)
        async throws
    {
        try await actionClient.submitPullRequestReview(
            owner: owner, repo: repo, number: number, event: event, body: body)
    }

    package func markNotificationDone(threadID: String) async throws {
        try await actionClient.markNotificationDone(threadID: threadID)
    }

    package func assignIssueToCopilot(owner: String, repo: String, number: Int, assignment: CopilotIssueAssignment)
        async throws
    {
        try await actionClient.assignIssueToCopilot(owner: owner, repo: repo, number: number, assignment: assignment)
    }

    package func startCopilotTask(owner: String, repo: String, request: StartCopilotTaskRequest) async throws
        -> TaskItem
    {
        try await actionClient.startCopilotTask(owner: owner, repo: repo, request: request)
    }
}
