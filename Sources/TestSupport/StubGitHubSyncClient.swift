import Foundation
public import Domain
public import GitHubAPI

/// Programmable `GitHubSyncProviding` for coordinator tests. Every fetch has a replaceable handler and a call count;
/// defaults return empty, successful results.
public actor StubGitHubSyncClient: GitHubSyncProviding {
    public typealias WorkHandler = @Sendable (WorkspaceScope, String) async throws -> WorkspaceWorkBatch
    public typealias NotificationsHandler = @Sendable (HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>>
    public typealias CopilotHandler = @Sendable (WorkspaceScope, HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>>
    public typealias FocusedDetailsHandler = @Sendable (String, String, Int) async throws -> FocusedPRDetails
    public typealias CapabilityHandler = @Sendable (String, String) async throws -> RepoCapability

    private var workHandler: WorkHandler
    private let notificationsHandler: NotificationsHandler
    private let copilotHandler: CopilotHandler
    private let focusedDetailsHandler: FocusedDetailsHandler
    private let capabilityHandler: CapabilityHandler

    public private(set) var workCallCount = 0
    public private(set) var notificationsCallCount = 0
    public private(set) var copilotCallCount = 0
    public private(set) var capabilityFetchCount = 0

    public init(
        workHandler: @escaping WorkHandler = { _, _ in WorkspaceWorkBatch() },
        notificationsHandler: @escaping NotificationsHandler = { _ in .modified(PaginatedItems(items: []), validator: nil) },
        copilotHandler: @escaping CopilotHandler = { _, _ in .modified(PaginatedItems(items: []), validator: nil) },
        focusedDetailsHandler: @escaping FocusedDetailsHandler = { _, _, _ in FocusedPRDetails() },
        capabilityHandler: @escaping CapabilityHandler = { owner, repo in
            RepoCapability(repoFullName: "\(owner)/\(repo)".lowercased(), copilotAvailable: false)
        }
    ) {
        self.workHandler = workHandler
        self.notificationsHandler = notificationsHandler
        self.copilotHandler = copilotHandler
        self.focusedDetailsHandler = focusedDetailsHandler
        self.capabilityHandler = capabilityHandler
    }

    public func setWorkHandler(_ handler: @escaping WorkHandler) {
        workHandler = handler
    }

    /// Makes every subsequent work fetch return `batch`.
    public func setWorkBatch(_ batch: WorkspaceWorkBatch) {
        workHandler = { _, _ in batch }
    }

    public func fetchWorkspaceWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkspaceWorkBatch {
        workCallCount += 1
        return try await workHandler(scope, currentUserLogin)
    }

    public func fetchNotifications(validator: HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> {
        notificationsCallCount += 1
        return try await notificationsHandler(validator)
    }

    public func fetchCopilotTasks(scope: WorkspaceScope, validator: HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> {
        copilotCallCount += 1
        return try await copilotHandler(scope, validator)
    }

    public func fetchFocusedPRDetails(owner: String, repo: String, number: Int, headSHA: String?) async throws -> FocusedPRDetails {
        try await focusedDetailsHandler(owner, repo, number)
    }

    public func fetchRecentComments(owner: String, repo: String, number: Int) async throws -> [TaskCommentSummary] {
        []
    }

    public func fetchRepoCopilotCapability(owner: String, repo: String) async throws -> RepoCapability {
        capabilityFetchCount += 1
        return try await capabilityHandler(owner, repo)
    }

    public func fetchWorkspaceRepositories(
        scope: WorkspaceScope,
        validator: HTTPValidator?
    ) async throws -> ConditionalResponse<[RepositorySummary]> {
        .modified([], validator: nil)
    }

    public func fetchRepoBranches(owner: String, repo: String, validator: HTTPValidator?) async throws -> ConditionalResponse<[String]> {
        .modified([], validator: nil)
    }
}
