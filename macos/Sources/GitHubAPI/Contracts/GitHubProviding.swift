package import Domain
package import Foundation

package struct HTTPValidator: Equatable, Sendable {
    package let cacheKey: String
    package let etag: String?
    package let lastModified: String?
    package let pollIntervalSeconds: Int?
    package let fetchedAt: Date
    package let nextEligibleAt: Date

    package init(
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

package enum ConditionalResponse<Value: Sendable>: Sendable {
    case notModified
    case modified(Value, validator: HTTPValidator?)
}

package struct APITraceEvent: Equatable, Sendable {
    package let timestamp: Date
    package let method: String
    package let operation: String
    package let statusCode: Int?
    package let wasNotModified: Bool
    package let durationMilliseconds: Int
    package let errorSummary: String?
    /// Successful GraphQL responses: returned node count and query cost (e.g. `10 nodes, cost 1`).
    package let detail: String?

    package init(
        timestamp: Date = Date(),
        method: String,
        operation: String,
        statusCode: Int? = nil,
        wasNotModified: Bool = false,
        durationMilliseconds: Int,
        errorSummary: String? = nil,
        detail: String? = nil
    ) {
        self.timestamp = timestamp
        self.method = method
        self.operation = operation
        self.statusCode = statusCode
        self.wasNotModified = wasNotModified
        self.durationMilliseconds = durationMilliseconds
        self.errorSummary = errorSummary
        self.detail = detail
    }
}

package enum IssueState: String, Sendable {
    case open
    case closed
}

package enum PRState: String, Sendable {
    case open
    case closed
}

package enum DeviceTokenPollResult: Equatable, Sendable {
    case authorized(accessToken: String, scopes: [String])
    case authorizationPending
    case slowDown(additionalSeconds: TimeInterval)
    case expiredToken
    case accessDenied
}

package struct AuthenticatedUserResult: Equatable, Sendable {
    package let user: AuthenticatedUser
    package let grantedScopes: [String]

    package init(user: AuthenticatedUser, grantedScopes: [String]) {
        self.user = user
        self.grantedScopes = grantedScopes
    }
}

package protocol GitHubAuthProviding: Sendable {
    func requestDeviceCode(scopes: [String]) async throws -> DeviceCodeChallenge
    func pollDeviceTokenOnce(deviceCode: String) async throws -> DeviceTokenPollResult
    func fetchAuthenticatedUser(token: String) async throws -> AuthenticatedUserResult
    func fetchOrganizations(token: String) async throws -> [WorkspaceSummary]
}

package struct PaginatedItems<Value: Sendable>: Sendable {
    package let items: [Value]
    package let pagesFetched: Int
    package let isTruncated: Bool

    package init(items: [Value], pagesFetched: Int = 1, isTruncated: Bool = false) {
        self.items = items
        self.pagesFetched = pagesFetched
        self.isTruncated = isTruncated
    }
}

package enum WorkSearchSlice: String, CaseIterable, Hashable, Sendable {
    case authoredPR
    case assignedPR
    case reviewRequested
    case assignedIssue
    case mention
    case ownedRepo
}

package struct WorkspaceWorkBatch: Equatable, Sendable {
    package let authoredPRs: [TaskItem]
    package let assignedPRs: [TaskItem]
    package let reviewRequestedPRs: [TaskItem]
    package let assignedIssues: [TaskItem]
    package let mentionedItems: [TaskItem]
    package let namespaceItems: [TaskItem]
    package let isTruncatedBySource: [WorkSearchSlice: Bool]
    package let partialErrors: [GitHubAPIError]
    package let rateLimitCost: Int?
    package let rateLimitRemaining: Int?

    package var allItems: [TaskItem] {
        authoredPRs + assignedPRs + reviewRequestedPRs + assignedIssues + mentionedItems + namespaceItems
    }

    package init(
        authoredPRs: [TaskItem] = [],
        assignedPRs: [TaskItem] = [],
        reviewRequestedPRs: [TaskItem] = [],
        assignedIssues: [TaskItem] = [],
        mentionedItems: [TaskItem] = [],
        namespaceItems: [TaskItem] = [],
        isTruncatedBySource: [WorkSearchSlice: Bool] = [:],
        partialErrors: [GitHubAPIError] = [],
        rateLimitCost: Int? = nil,
        rateLimitRemaining: Int? = nil
    ) {
        self.authoredPRs = authoredPRs
        self.assignedPRs = assignedPRs
        self.reviewRequestedPRs = reviewRequestedPRs
        self.assignedIssues = assignedIssues
        self.mentionedItems = mentionedItems
        self.namespaceItems = namespaceItems
        self.isTruncatedBySource = isTruncatedBySource
        self.partialErrors = partialErrors
        self.rateLimitCost = rateLimitCost
        self.rateLimitRemaining = rateLimitRemaining
    }
}

package struct CheckRunDetail: Equatable, Sendable {
    package let name: String
    package let status: String
    package let conclusion: String?
    package let detailsURL: URL?

    package init(name: String, status: String, conclusion: String? = nil, detailsURL: URL? = nil) {
        self.name = name
        self.status = status
        self.conclusion = conclusion
        self.detailsURL = detailsURL
    }
}

package struct TaskCommentSummary: Identifiable, Equatable, Sendable {
    package let id: Int
    package let authorLogin: String
    package let authorAvatarURL: URL?
    package let isAuthorBot: Bool
    package let body: String
    package let updatedAt: Date
    package let url: URL?

    package init(
        id: Int,
        authorLogin: String,
        authorAvatarURL: URL? = nil,
        isAuthorBot: Bool = false,
        body: String,
        updatedAt: Date,
        url: URL? = nil
    ) {
        self.id = id
        self.authorLogin = authorLogin
        self.authorAvatarURL = authorAvatarURL
        self.isAuthorBot = isAuthorBot
        self.body = body
        self.updatedAt = updatedAt
        self.url = url
    }
}

package struct FocusedTaskActors: Equatable, Sendable {
    package let author: TaskActor?
    package let initiator: TaskInitiator?
    package let body: String?

    package init(
        author: TaskActor? = nil,
        initiator: TaskInitiator? = nil,
        body: String? = nil
    ) {
        self.author = author
        self.initiator = initiator
        self.body = body
    }
}

package struct FocusedPRDetails: Equatable, Sendable {
    package let headRefName: String?
    package let baseRefName: String?
    package let headSHA: String?
    package let mergeableState: SignalAvailability<MergeableState>
    package let failingChecks: [CheckRunDetail]
    package let body: String?

    package init(
        headRefName: String? = nil,
        baseRefName: String? = nil,
        headSHA: String? = nil,
        mergeableState: SignalAvailability<MergeableState> = .unknown(reason: "unavailable"),
        failingChecks: [CheckRunDetail] = [],
        body: String? = nil
    ) {
        self.headRefName = headRefName
        self.baseRefName = baseRefName
        self.headSHA = headSHA
        self.mergeableState = mergeableState
        self.failingChecks = failingChecks
        self.body = body
    }
}

/// Everything the focused card shows beyond the cached item, from one `FocusedPullRequest` / `FocusedIssue` query
/// (docs/github-fetch-redesign.md §9).
package struct FocusedTaskEnrichment: Equatable, Sendable {
    package let actors: FocusedTaskActors
    /// Branches, head SHA, merge state, failing checks, and body; nil for issues.
    package let pullRequest: FocusedPRDetails?
    /// The newest comments (up to 10), oldest first; empty when not requested.
    package let recentComments: [TaskCommentSummary]

    package init(
        actors: FocusedTaskActors = FocusedTaskActors(),
        pullRequest: FocusedPRDetails? = nil,
        recentComments: [TaskCommentSummary] = []
    ) {
        self.actors = actors
        self.pullRequest = pullRequest
        self.recentComments = recentComments
    }
}

package struct GitHubEventSubscription: Equatable, Sendable {
    package let id: String
    package let resourceURL: URL
    package let eventTypes: [GitHubEventType]
    package let createdAt: Date
    package let expiresAt: Date
    package let url: URL?
    package let eventsURL: URL?

    package init(
        id: String,
        resourceURL: URL,
        eventTypes: [GitHubEventType],
        createdAt: Date,
        expiresAt: Date,
        url: URL? = nil,
        eventsURL: URL? = nil
    ) {
        self.id = id
        self.resourceURL = resourceURL
        self.eventTypes = eventTypes
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.url = url
        self.eventsURL = eventsURL
    }
}

package struct CreateSubscriptionResult: Equatable, Sendable {
    package let subscription: GitHubEventSubscription
    package let wasCreated: Bool

    package init(subscription: GitHubEventSubscription, wasCreated: Bool) {
        self.subscription = subscription
        self.wasCreated = wasCreated
    }
}

package struct GitHubCloudEvent: Equatable, Sendable {
    package let id: String
    package let type: GitHubEventType
    package let rawType: String
    package let time: Date?
    package let apiURL: URL?
    package let conclusion: String?

    package init(
        id: String,
        type: GitHubEventType,
        rawType: String,
        time: Date? = nil,
        apiURL: URL? = nil,
        conclusion: String? = nil
    ) {
        self.id = id
        self.type = type
        self.rawType = rawType
        self.time = time
        self.apiURL = apiURL
        self.conclusion = conclusion
    }
}

package struct GitHubStreamEnd: Equatable, Sendable {
    package let outcome: String
    package let reason: String?

    package init(outcome: String, reason: String? = nil) {
        self.outcome = outcome
        self.reason = reason
    }
}

package enum GitHubStreamMessage: Equatable, Sendable {
    case heartbeat
    case event(GitHubCloudEvent)
    case streamEnd(GitHubStreamEnd)
}

package protocol GitHubEventStreamProviding: Sendable {
    func checkAvailability() async throws -> EventStreamAvailability
    func createSubscription(resourceURL: URL, eventTypes: [GitHubEventType]) async throws
        -> CreateSubscriptionResult
    func getSubscription(id: String) async throws -> GitHubEventSubscription
    func listSubscriptions(limit: Int) async throws -> [GitHubEventSubscription]
    func deleteSubscription(id: String) async throws
    func openEventStream(subscriptionID: String) async throws -> AsyncThrowingStream<GitHubStreamMessage, any Error>
}

package protocol GitHubSyncProviding: Sendable {
    func fetchWorkspaceWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkspaceWorkBatch
    /// Identity-only work searches (one request per search). Throws only when every search fails or on `401`.
    func discoverWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkDiscovery
    /// Fetches the requested tiers for each node in `nodes(ids:)` batches, calling `onBatch` as each batch lands.
    func hydrateWork(
        _ requests: [WorkHydrationRequest],
        currentUserLogin: String,
        onBatch: @escaping @Sendable (WorkHydrationBatch) async -> Void
    ) async throws -> WorkHydrationResult
    func fetchPullRequest(owner: String, repo: String, number: Int, currentUserLogin: String) async throws -> TaskItem?
    func fetchNotifications(validator: HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>>
    func fetchCopilotTasks(scope: WorkspaceScope, validator: HTTPValidator?) async throws -> ConditionalResponse<
        PaginatedItems<TaskItem>
    >
    /// Focused-card detail for a PR or issue in one GraphQL request (`includeComments` adds the newest 10 comments).
    func fetchFocusedTask(_ task: TaskItem, currentUserLogin: String, includeComments: Bool) async throws
        -> FocusedTaskEnrichment
    func fetchAvatarData(url: URL) async throws -> Data
    func fetchRepoCopilotCapability(owner: String, repo: String) async throws -> RepoCapability
    func fetchPullRequestMergeOptions(owner: String, repo: String, number: Int) async throws -> PullRequestMergeOptions
    func fetchPullRequestPendingWorkflows(owner: String, repo: String, number: Int) async throws
        -> PullRequestPendingWorkflows
    func fetchWorkspaceRepositories(scope: WorkspaceScope, validator: HTTPValidator?) async throws
        -> ConditionalResponse<[RepositorySummary]>
    func fetchRepoBranches(owner: String, repo: String, validator: HTTPValidator?) async throws -> ConditionalResponse<
        [String]
    >
}

package protocol GitHubActionProviding: Sendable {
    func postComment(owner: String, repo: String, number: Int, body: String) async throws
    func updateIssueState(owner: String, repo: String, number: Int, state: IssueState, reason: IssueStateReason?)
        async throws
    func updatePullRequestState(owner: String, repo: String, number: Int, state: PRState) async throws
    func mergePullRequest(owner: String, repo: String, number: Int, method: MergeMethod, expectedHeadSHA: String)
        async throws
    func approveWorkflowRun(owner: String, repo: String, runID: Int) async throws
    func rerunWorkflowRun(owner: String, repo: String, runID: Int) async throws
    func submitPullRequestReview(owner: String, repo: String, number: Int, event: ReviewEvent, body: String?)
        async throws
    func markNotificationDone(threadID: String) async throws
    func assignIssueToCopilot(owner: String, repo: String, number: Int, assignment: CopilotIssueAssignment) async throws
    func startCopilotTask(owner: String, repo: String, request: StartCopilotTaskRequest) async throws -> TaskItem
}
