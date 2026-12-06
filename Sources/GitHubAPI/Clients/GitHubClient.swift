public import Domain

/// Unified facade delegating Auth, Sync, and Action protocols to specialized internal clients.
public actor GitHubClient: GitHubAuthProviding, GitHubSyncProviding, GitHubActionProviding {
    private let authClient: GitHubAuthClient
    private let syncClient: GitHubSyncClient

    public init(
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
    }

    public func requestDeviceCode(scopes: [String] = GitHubAuthClient.defaultRequestedScopes) async throws -> DeviceCodeChallenge {
        try await authClient.requestDeviceCode(scopes: scopes)
    }

    public func pollDeviceTokenOnce(deviceCode: String) async throws -> DeviceTokenPollResult {
        try await authClient.pollDeviceTokenOnce(deviceCode: deviceCode)
    }

    public func fetchAuthenticatedUser(token: String) async throws -> AuthenticatedUserResult {
        try await authClient.fetchAuthenticatedUser(token: token)
    }

    public func fetchOrganizations(token: String) async throws -> [WorkspaceSummary] {
        try await authClient.fetchOrganizations(token: token)
    }

    public func fetchWorkspaceWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkspaceWorkBatch {
        try await syncClient.fetchWorkspaceWork(scope: scope, currentUserLogin: currentUserLogin)
    }

    public func fetchNotifications(validator: HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> {
        try await syncClient.fetchNotifications(validator: validator)
    }

    public func fetchCopilotTasks(scope: WorkspaceScope, validator: HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> {
        try await syncClient.fetchCopilotTasks(scope: scope, validator: validator)
    }

    public func fetchFocusedPRDetails(owner: String, repo: String, number: Int, headSHA: String?) async throws -> FocusedPRDetails {
        try await syncClient.fetchFocusedPRDetails(owner: owner, repo: repo, number: number, headSHA: headSHA)
    }

    public func fetchRecentComments(owner: String, repo: String, number: Int) async throws -> [TaskCommentSummary] {
        try await syncClient.fetchRecentComments(owner: owner, repo: repo, number: number)
    }

    public func fetchRepoCopilotCapability(owner: String, repo: String) async throws -> RepoCapability {
        try await syncClient.fetchRepoCopilotCapability(owner: owner, repo: repo)
    }

    public func fetchWorkspaceRepositories(
        scope: WorkspaceScope,
        validator: HTTPValidator?
    ) async throws -> ConditionalResponse<[RepositorySummary]> {
        try await syncClient.fetchWorkspaceRepositories(scope: scope, validator: validator)
    }

    public func fetchRepoBranches(
        owner: String,
        repo: String,
        validator: HTTPValidator?
    ) async throws -> ConditionalResponse<[String]> {
        try await syncClient.fetchRepoBranches(owner: owner, repo: repo, validator: validator)
    }

    public func postComment(owner: String, repo: String, number: Int, body: String) async throws {
        assertNotMainThread()
        throw GitHubAPIError.notImplemented("postComment")
    }

    public func updateIssueState(owner: String, repo: String, number: Int, state: IssueState, reason: IssueStateReason?) async throws {
        assertNotMainThread()
        throw GitHubAPIError.notImplemented("updateIssueState")
    }

    public func updatePullRequestState(owner: String, repo: String, number: Int, state: PRState) async throws {
        assertNotMainThread()
        throw GitHubAPIError.notImplemented("updatePullRequestState")
    }

    public func submitPullRequestReview(owner: String, repo: String, number: Int, event: ReviewEvent, body: String?) async throws {
        assertNotMainThread()
        throw GitHubAPIError.notImplemented("submitPullRequestReview")
    }

    public func markNotificationRead(threadID: String) async throws {
        assertNotMainThread()
        throw GitHubAPIError.notImplemented("markNotificationRead")
    }

    public func assignIssueToCopilot(owner: String, repo: String, number: Int, assignment: CopilotIssueAssignment) async throws {
        assertNotMainThread()
        throw GitHubAPIError.notImplemented("assignIssueToCopilot")
    }

    public func startCopilotTask(owner: String, repo: String, request: StartCopilotTaskRequest) async throws -> TaskItem {
        assertNotMainThread()
        throw GitHubAPIError.notImplemented("startCopilotTask")
    }
}
