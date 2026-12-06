public import Foundation
public import Domain

public struct HTTPValidator: Equatable, Sendable {
    public let cacheKey: String
    public let etag: String?
    public let lastModified: String?
    public let pollIntervalSeconds: Int?
    public let fetchedAt: Date
    public let nextEligibleAt: Date

    public init(
        cacheKey: String,
        etag: String? = nil,
        lastModified: String? = nil,
        pollIntervalSeconds: Int? = nil,
        fetchedAt: Date,
        nextEligibleAt: Date
    ) {
        self.cacheKey = cacheKey
        self.etag = etag
        self.lastModified = lastModified
        self.pollIntervalSeconds = pollIntervalSeconds
        self.fetchedAt = fetchedAt
        self.nextEligibleAt = nextEligibleAt
    }
}

public enum ConditionalResponse<Value: Sendable>: Sendable {
    case notModified
    case modified(Value, validator: HTTPValidator?)
}

public struct APITraceEvent: Equatable, Sendable {
    public let timestamp: Date
    public let method: String
    public let operation: String
    public let statusCode: Int?
    public let wasNotModified: Bool
    public let durationMilliseconds: Int
    public let errorSummary: String?

    public init(
        timestamp: Date = Date(),
        method: String,
        operation: String,
        statusCode: Int? = nil,
        wasNotModified: Bool = false,
        durationMilliseconds: Int,
        errorSummary: String? = nil
    ) {
        self.timestamp = timestamp
        self.method = method
        self.operation = operation
        self.statusCode = statusCode
        self.wasNotModified = wasNotModified
        self.durationMilliseconds = durationMilliseconds
        self.errorSummary = errorSummary
    }
}

public enum IssueState: String, Sendable {
    case open
    case closed
}

public enum IssueStateReason: String, Sendable {
    case completed
    case notPlanned = "not_planned"
}

public enum PRState: String, Sendable {
    case open
    case closed
}

public enum ReviewEvent: String, Sendable {
    case approve = "APPROVE"
    case requestChanges = "REQUEST_CHANGES"
    case comment = "COMMENT"
}

public struct CopilotIssueAssignment: Equatable, Sendable {
    public let targetRepo: String
    public let baseBranch: String?
    public let customInstructions: String?
    public let customAgent: String?
    public let model: String?

    public init(
        targetRepo: String,
        baseBranch: String? = nil,
        customInstructions: String? = nil,
        customAgent: String? = nil,
        model: String? = nil
    ) {
        self.targetRepo = targetRepo
        self.baseBranch = baseBranch
        self.customInstructions = customInstructions
        self.customAgent = customAgent
        self.model = model
    }
}

public struct StartCopilotTaskRequest: Equatable, Sendable {
    public let prompt: String
    public let baseRef: String?
    public let model: String?
    public let customAgent: String?
    public let createPullRequest: Bool

    public init(
        prompt: String,
        baseRef: String? = nil,
        model: String? = nil,
        customAgent: String? = nil,
        createPullRequest: Bool = true
    ) {
        self.prompt = prompt
        self.baseRef = baseRef
        self.model = model
        self.customAgent = customAgent
        self.createPullRequest = createPullRequest
    }
}

public enum DeviceTokenPollResult: Equatable, Sendable {
    case authorized(accessToken: String, scopes: [String])
    case authorizationPending
    case slowDown(additionalSeconds: TimeInterval)
    case expiredToken
    case accessDenied
}

public struct AuthenticatedUserResult: Equatable, Sendable {
    public let user: AuthenticatedUser
    public let grantedScopes: [String]

    public init(user: AuthenticatedUser, grantedScopes: [String]) {
        self.user = user
        self.grantedScopes = grantedScopes
    }
}

public protocol GitHubAuthProviding: Sendable {
    func requestDeviceCode(scopes: [String]) async throws -> DeviceCodeChallenge
    func pollDeviceTokenOnce(deviceCode: String) async throws -> DeviceTokenPollResult
    func fetchAuthenticatedUser(token: String) async throws -> AuthenticatedUserResult
    func fetchOrganizations(token: String) async throws -> [WorkspaceSummary]
}

public struct PaginatedItems<Value: Sendable>: Sendable {
    public let items: [Value]
    public let pagesFetched: Int
    public let isTruncated: Bool

    public init(items: [Value], pagesFetched: Int = 1, isTruncated: Bool = false) {
        self.items = items
        self.pagesFetched = pagesFetched
        self.isTruncated = isTruncated
    }
}

public struct WorkspaceWorkBatch: Equatable, Sendable {
    public let authoredPRs: [TaskItem]
    public let assignedPRs: [TaskItem]
    public let reviewRequestedPRs: [TaskItem]
    public let assignedIssues: [TaskItem]
    public let mentionedItems: [TaskItem]
    public let isTruncatedBySource: [String: Bool]
    public let partialErrors: [GitHubAPIError]
    public let rateLimitCost: Int?
    public let rateLimitRemaining: Int?

    public var allItems: [TaskItem] {
        authoredPRs + assignedPRs + reviewRequestedPRs + assignedIssues + mentionedItems
    }

    public init(
        authoredPRs: [TaskItem] = [],
        assignedPRs: [TaskItem] = [],
        reviewRequestedPRs: [TaskItem] = [],
        assignedIssues: [TaskItem] = [],
        mentionedItems: [TaskItem] = [],
        isTruncatedBySource: [String: Bool] = [:],
        partialErrors: [GitHubAPIError] = [],
        rateLimitCost: Int? = nil,
        rateLimitRemaining: Int? = nil
    ) {
        self.authoredPRs = authoredPRs
        self.assignedPRs = assignedPRs
        self.reviewRequestedPRs = reviewRequestedPRs
        self.assignedIssues = assignedIssues
        self.mentionedItems = mentionedItems
        self.isTruncatedBySource = isTruncatedBySource
        self.partialErrors = partialErrors
        self.rateLimitCost = rateLimitCost
        self.rateLimitRemaining = rateLimitRemaining
    }
}

public struct CheckRunDetail: Equatable, Sendable {
    public let name: String
    public let status: String
    public let conclusion: String?
    public let detailsURL: URL?

    public init(name: String, status: String, conclusion: String? = nil, detailsURL: URL? = nil) {
        self.name = name
        self.status = status
        self.conclusion = conclusion
        self.detailsURL = detailsURL
    }
}

public struct TaskCommentSummary: Identifiable, Equatable, Sendable {
    public let id: Int
    public let authorLogin: String
    public let isAuthorBot: Bool
    public let body: String
    public let updatedAt: Date
    public let url: URL?

    public init(
        id: Int,
        authorLogin: String,
        isAuthorBot: Bool = false,
        body: String,
        updatedAt: Date,
        url: URL? = nil
    ) {
        self.id = id
        self.authorLogin = authorLogin
        self.isAuthorBot = isAuthorBot
        self.body = body
        self.updatedAt = updatedAt
        self.url = url
    }
}

public struct FocusedPRDetails: Equatable, Sendable {
    public let headRefName: String?
    public let baseRefName: String?
    public let headSHA: String?
    public let mergeableState: SignalAvailability<MergeableState>
    public let failingChecks: [CheckRunDetail]
    public let recentComments: [TaskCommentSummary]
    public let body: String?

    public init(
        headRefName: String? = nil,
        baseRefName: String? = nil,
        headSHA: String? = nil,
        mergeableState: SignalAvailability<MergeableState> = .unknown(reason: "unavailable"),
        failingChecks: [CheckRunDetail] = [],
        recentComments: [TaskCommentSummary] = [],
        body: String? = nil
    ) {
        self.headRefName = headRefName
        self.baseRefName = baseRefName
        self.headSHA = headSHA
        self.mergeableState = mergeableState
        self.failingChecks = failingChecks
        self.recentComments = recentComments
        self.body = body
    }
}

public protocol GitHubSyncProviding: Sendable {
    func fetchWorkspaceWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkspaceWorkBatch
    func fetchNotifications(validator: HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>>
    func fetchCopilotTasks(scope: WorkspaceScope, validator: HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>>
    func fetchFocusedPRDetails(owner: String, repo: String, number: Int, headSHA: String?) async throws -> FocusedPRDetails
    func fetchRecentComments(owner: String, repo: String, number: Int) async throws -> [TaskCommentSummary]
    func fetchRepoCopilotCapability(owner: String, repo: String) async throws -> RepoCapability
    func fetchWorkspaceRepositories(scope: WorkspaceScope, validator: HTTPValidator?) async throws -> ConditionalResponse<[RepositorySummary]>
    func fetchRepoBranches(owner: String, repo: String, validator: HTTPValidator?) async throws -> ConditionalResponse<[String]>
}

public protocol GitHubActionProviding: Sendable {
    func postComment(owner: String, repo: String, number: Int, body: String) async throws
    func updateIssueState(owner: String, repo: String, number: Int, state: IssueState, reason: IssueStateReason?) async throws
    func updatePullRequestState(owner: String, repo: String, number: Int, state: PRState) async throws
    func submitPullRequestReview(owner: String, repo: String, number: Int, event: ReviewEvent, body: String?) async throws
    func markNotificationRead(threadID: String) async throws
    func assignIssueToCopilot(owner: String, repo: String, number: Int, assignment: CopilotIssueAssignment) async throws
    func startCopilotTask(owner: String, repo: String, request: StartCopilotTaskRequest) async throws -> TaskItem
}
