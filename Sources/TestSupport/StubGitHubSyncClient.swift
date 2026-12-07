package import Domain
import Foundation
package import GitHubAPI

/// Programmable `GitHubSyncProviding` for coordinator tests. Every fetch has a replaceable handler and a call count;
/// defaults return empty, successful results.
package actor StubGitHubSyncClient: GitHubSyncProviding {
    package typealias WorkHandler = @Sendable (WorkspaceScope, String) async throws -> WorkspaceWorkBatch
    package typealias NotificationsHandler =
        @Sendable (HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>>
    package typealias CopilotHandler =
        @Sendable (WorkspaceScope, HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>>
    package typealias FocusedDetailsHandler = @Sendable (String, String, Int) async throws -> FocusedPRDetails
    package typealias CapabilityHandler = @Sendable (String, String) async throws -> RepoCapability
    package typealias MergeOptionsHandler =
        @Sendable (String, String, Int) async throws -> PullRequestMergeOptions
    package typealias PendingWorkflowsHandler =
        @Sendable (String, String, Int) async throws -> PullRequestPendingWorkflows
    package typealias BranchesHandler =
        @Sendable (String, String, HTTPValidator?) async throws -> ConditionalResponse<[String]>

    private var workHandler: WorkHandler
    private let notificationsHandler: NotificationsHandler
    private let copilotHandler: CopilotHandler
    private let focusedDetailsHandler: FocusedDetailsHandler
    private let capabilityHandler: CapabilityHandler
    private let branchesHandler: BranchesHandler
    private let mergeOptionsHandler: MergeOptionsHandler
    private let pendingWorkflowsHandler: PendingWorkflowsHandler

    package private(set) var workCallCount = 0
    package private(set) var notificationsCallCount = 0
    package private(set) var copilotCallCount = 0
    package private(set) var capabilityFetchCount = 0
    package private(set) var branchesFetchCount = 0

    package init(
        workHandler: @escaping WorkHandler = { _, _ in WorkspaceWorkBatch() },
        notificationsHandler: @escaping NotificationsHandler = { _ in
            .modified(PaginatedItems(items: []), validator: nil)
        },
        copilotHandler: @escaping CopilotHandler = { _, _ in .modified(PaginatedItems(items: []), validator: nil) },
        focusedDetailsHandler: @escaping FocusedDetailsHandler = { _, _, _ in FocusedPRDetails() },
        capabilityHandler: @escaping CapabilityHandler = { owner, repo in
            RepoCapability(repoFullName: "\(owner)/\(repo)".lowercased(), copilotAvailable: false)
        },
        branchesHandler: @escaping BranchesHandler = { _, _, _ in .modified([], validator: nil) },
        mergeOptionsHandler: @escaping MergeOptionsHandler = { _, _, _ in
            PullRequestMergeOptions(allowedMethods: [.merge], defaultMethod: .merge, headSHA: "head-sha")
        },
        pendingWorkflowsHandler: @escaping PendingWorkflowsHandler = { _, _, _ in
            PullRequestPendingWorkflows(isCrossRepository: false, headSHA: "head-sha", runIDs: [])
        }
    ) {
        self.workHandler = workHandler
        self.notificationsHandler = notificationsHandler
        self.copilotHandler = copilotHandler
        self.focusedDetailsHandler = focusedDetailsHandler
        self.capabilityHandler = capabilityHandler
        self.branchesHandler = branchesHandler
        self.mergeOptionsHandler = mergeOptionsHandler
        self.pendingWorkflowsHandler = pendingWorkflowsHandler
    }

    package func setWorkHandler(_ handler: @escaping WorkHandler) {
        workHandler = handler
    }

    /// Makes every subsequent work fetch return `batch`.
    package func setWorkBatch(_ batch: WorkspaceWorkBatch) {
        workHandler = { _, _ in batch }
    }

    package func fetchWorkspaceWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkspaceWorkBatch
    {
        workCallCount += 1
        return try await workHandler(scope, currentUserLogin)
    }

    package func fetchNotifications(validator: HTTPValidator?) async throws -> ConditionalResponse<
        PaginatedItems<TaskItem>
    > {
        notificationsCallCount += 1
        return try await notificationsHandler(validator)
    }

    package func fetchCopilotTasks(scope: WorkspaceScope, validator: HTTPValidator?) async throws
        -> ConditionalResponse<PaginatedItems<TaskItem>>
    {
        copilotCallCount += 1
        return try await copilotHandler(scope, validator)
    }

    package func fetchFocusedPRDetails(owner: String, repo: String, number: Int, headSHA: String?) async throws
        -> FocusedPRDetails
    {
        try await focusedDetailsHandler(owner, repo, number)
    }

    package func fetchRecentComments(owner: String, repo: String, number: Int) async throws -> [TaskCommentSummary] {
        []
    }

    package func fetchRepoCopilotCapability(owner: String, repo: String) async throws -> RepoCapability {
        capabilityFetchCount += 1
        return try await capabilityHandler(owner, repo)
    }

    package func fetchWorkspaceRepositories(
        scope: WorkspaceScope,
        validator: HTTPValidator?
    ) async throws -> ConditionalResponse<[RepositorySummary]> {
        .modified([], validator: nil)
    }

    package func fetchPullRequestMergeOptions(owner: String, repo: String, number: Int) async throws
        -> PullRequestMergeOptions
    {
        try await mergeOptionsHandler(owner, repo, number)
    }

    package func fetchPullRequestPendingWorkflows(owner: String, repo: String, number: Int) async throws
        -> PullRequestPendingWorkflows
    {
        try await pendingWorkflowsHandler(owner, repo, number)
    }

    package func fetchRepoBranches(owner: String, repo: String, validator: HTTPValidator?) async throws
        -> ConditionalResponse<[String]>
    {
        branchesFetchCount += 1
        return try await branchesHandler(owner, repo, validator)
    }
}
