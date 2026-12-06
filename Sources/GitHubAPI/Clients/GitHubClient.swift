public import Domain

/// Scaffold client enforcing off-main execution; full REST/GraphQL endpoints are wired in Step 2.
public actor GitHubClient: GitHubAuthProviding, GitHubSyncProviding, GitHubActionProviding {
    private let transport: any HTTPTransport
    private let authClient: GitHubAuthClient
    private let traceHandler: @Sendable (APITraceEvent) async -> Void

    public init(
        transport: any HTTPTransport,
        clientID: String,
        traceHandler: @escaping @Sendable (APITraceEvent) async -> Void = { _ in }
    ) {
        self.transport = transport
        self.authClient = GitHubAuthClient(transport: transport, clientID: clientID, traceHandler: traceHandler)
        self.traceHandler = traceHandler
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

    public func fetchWorkspaceItems(scope: WorkspaceScope, currentUserLogin: String) async throws -> [TaskItem] {
        assertNotMainThread()
        return []
    }

    public func fetchNotifications(validator: HTTPValidator?) async throws -> ConditionalResponse<[TaskItem]> {
        assertNotMainThread()
        return .modified([], validator: nil)
    }

    public func fetchCopilotTasks(scope: WorkspaceScope, validator: HTTPValidator?) async throws -> ConditionalResponse<[TaskItem]> {
        assertNotMainThread()
        return .modified([], validator: nil)
    }

    public func fetchRepoCopilotCapability(owner: String, repo: String) async throws -> RepoCapability {
        assertNotMainThread()
        return RepoCapability(repoFullName: "\(owner)/\(repo)".lowercased(), copilotAvailable: false)
    }

    public func fetchWorkspaceRepositories(
        scope: WorkspaceScope,
        validator: HTTPValidator?
    ) async throws -> ConditionalResponse<[RepositorySummary]> {
        assertNotMainThread()
        return .modified([], validator: nil)
    }

    public func fetchRepoBranches(
        owner: String,
        repo: String,
        validator: HTTPValidator?
    ) async throws -> ConditionalResponse<[String]> {
        assertNotMainThread()
        return .modified([], validator: nil)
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
