package import Domain
package import Foundation
package import GitHubAPI

/// Programmable `GitHubSyncProviding` for coordinator tests. Every fetch has a replaceable handler and a call count;
/// defaults return empty, successful results.
package actor StubGitHubSyncClient: GitHubSyncProviding {
    package typealias WorkHandler = @Sendable (WorkspaceScope, String) async throws -> WorkspaceWorkBatch
    package typealias SinglePullRequestHandler = @Sendable (String, String, Int, String) async throws -> TaskItem?
    package typealias NotificationsHandler =
        @Sendable (HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>>
    package typealias CopilotHandler =
        @Sendable (WorkspaceScope, HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>>
    package typealias FocusedDetailsHandler = @Sendable (String, String, Int) async throws -> FocusedPRDetails
    package typealias FocusedActorsHandler = @Sendable (TaskItem, String) async throws -> FocusedTaskActors
    package typealias AvatarDataHandler = @Sendable (URL) async throws -> Data
    package typealias RecentCommentsHandler = @Sendable (String, String, Int) async throws -> [TaskCommentSummary]
    package typealias CapabilityHandler = @Sendable (String, String) async throws -> RepoCapability
    package typealias MergeOptionsHandler =
        @Sendable (String, String, Int) async throws -> PullRequestMergeOptions
    package typealias PendingWorkflowsHandler =
        @Sendable (String, String, Int) async throws -> PullRequestPendingWorkflows
    package typealias BranchesHandler =
        @Sendable (String, String, HTTPValidator?) async throws -> ConditionalResponse<[String]>

    private var workHandler: WorkHandler
    private var singlePullRequestHandler: SinglePullRequestHandler
    private let notificationsHandler: NotificationsHandler
    private let copilotHandler: CopilotHandler
    private let focusedDetailsHandler: FocusedDetailsHandler
    private let focusedActorsHandler: FocusedActorsHandler
    private let avatarDataHandler: AvatarDataHandler
    private let recentCommentsHandler: RecentCommentsHandler
    private let capabilityHandler: CapabilityHandler
    private let branchesHandler: BranchesHandler
    private let mergeOptionsHandler: MergeOptionsHandler
    private let pendingWorkflowsHandler: PendingWorkflowsHandler

    /// Counts work fetches through either path (`fetchWorkspaceWork` or `discoverWork`).
    package private(set) var workCallCount = 0
    package private(set) var hydrationRequests: [WorkHydrationRequest] = []
    /// Latest work batch per scope, served back by `hydrateWork` (the stub's view of what GitHub has).
    private var latestWorkItems: [TaskCanonicalID: TaskItem] = [:]
    package private(set) var singlePullRequestCallCount = 0
    package private(set) var focusedTaskCallCount = 0
    package private(set) var notificationsCallCount = 0
    package private(set) var copilotCallCount = 0
    package private(set) var capabilityFetchCount = 0
    package private(set) var branchesFetchCount = 0

    package init(
        workHandler: @escaping WorkHandler = { _, _ in WorkspaceWorkBatch() },
        singlePullRequestHandler: @escaping SinglePullRequestHandler = { _, _, _, _ in nil },
        notificationsHandler: @escaping NotificationsHandler = { _ in
            .modified(PaginatedItems(items: []), validator: nil)
        },
        copilotHandler: @escaping CopilotHandler = { _, _ in .modified(PaginatedItems(items: []), validator: nil) },
        focusedDetailsHandler: @escaping FocusedDetailsHandler = { _, _, _ in FocusedPRDetails() },
        focusedActorsHandler: @escaping FocusedActorsHandler = { _, _ in FocusedTaskActors() },
        avatarDataHandler: @escaping AvatarDataHandler = { _ in Data() },
        recentCommentsHandler: @escaping RecentCommentsHandler = { _, _, _ in [] },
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
        self.singlePullRequestHandler = singlePullRequestHandler
        self.notificationsHandler = notificationsHandler
        self.copilotHandler = copilotHandler
        self.focusedDetailsHandler = focusedDetailsHandler
        self.focusedActorsHandler = focusedActorsHandler
        self.avatarDataHandler = avatarDataHandler
        self.recentCommentsHandler = recentCommentsHandler
        self.capabilityHandler = capabilityHandler
        self.branchesHandler = branchesHandler
        self.mergeOptionsHandler = mergeOptionsHandler
        self.pendingWorkflowsHandler = pendingWorkflowsHandler
    }

    package func setWorkHandler(_ handler: @escaping WorkHandler) {
        workHandler = handler
    }

    package func setSinglePullRequestHandler(_ handler: @escaping SinglePullRequestHandler) {
        singlePullRequestHandler = handler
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

    /// Discovery derived from the work handler's batch: each slice's items become identity-only nodes.
    package func discoverWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkDiscovery {
        workCallCount += 1
        let batch = try await workHandler(scope, currentUserLogin)
        for item in TaskDeduplicator().deduplicate(batch.allItems) {
            latestWorkItems[item.canonicalID] = item
        }
        var slices: [(WorkSearchSlice, [TaskItem])] = [
            (.authoredPR, batch.authoredPRs),
            (.assignedPR, batch.assignedPRs),
            (.reviewRequested, batch.reviewRequestedPRs),
            (.assignedIssue, batch.assignedIssues),
            (.mention, batch.mentionedItems),
        ]
        if case .personal = scope {
            slices.append((.ownedRepo, batch.namespaceItems))
        }
        var nodesBySlice: [WorkSearchSlice: [DiscoveredWorkNode]] = [:]
        for (slice, items) in slices {
            nodesBySlice[slice] = items.compactMap { item in
                guard let number = item.number, item.kind == .pullRequest || item.kind == .issue else { return nil }
                return DiscoveredWorkNode(
                    canonicalID: item.canonicalID,
                    nodeID: item.canonicalID.rawValue,
                    repoOwner: item.repoOwner,
                    repoName: item.repoName,
                    kind: item.kind,
                    number: number,
                    isOpen: item.isOpen,
                    isDraft: item.prHealth?.isDraft ?? false,
                    updatedAt: item.updatedAt,
                    sources: item.sources
                )
            }
        }
        return WorkDiscovery(
            nodesBySlice: nodesBySlice,
            isTruncatedBySlice: batch.isTruncatedBySource,
            partialErrors: batch.partialErrors
        )
    }

    /// Serves the latest discovered batch's full items; storage keeps only the requested tiers' fields.
    package func hydrateWork(
        _ requests: [WorkHydrationRequest],
        currentUserLogin: String,
        onBatch: @escaping @Sendable (WorkHydrationBatch) async -> Void
    ) async throws -> WorkHydrationResult {
        hydrationRequests.append(contentsOf: requests)
        var byTiers: [Set<FieldTier>: [WorkHydrationRequest]] = [:]
        for request in requests {
            byTiers[request.tiers, default: []].append(request)
        }
        var hydrated = 0
        var remaining = requests.count
        for (tiers, group) in byTiers {
            remaining -= group.count
            let items = group.compactMap { latestWorkItems[$0.canonicalID] }
            guard !items.isEmpty else { continue }
            hydrated += items.count
            await onBatch(
                WorkHydrationBatch(
                    items: items,
                    tiers: tiers,
                    nodeIDs: Dictionary(group.map { ($0.canonicalID, $0.nodeID) }, uniquingKeysWith: { a, _ in a }),
                    remainingRequestCount: remaining
                ))
        }
        return WorkHydrationResult(hydratedCount: hydrated, requestCount: byTiers.count)
    }

    /// Changes what GitHub returns for `item` on later hydrations (e.g. CI finishing before an Event Streams event).
    package func setRemoteItem(_ item: TaskItem) {
        latestWorkItems[item.canonicalID] = item
    }

    package func resetHydrationRequests() {
        hydrationRequests = []
    }

    package func fetchPullRequest(owner: String, repo: String, number: Int, currentUserLogin: String) async throws
        -> TaskItem?
    {
        singlePullRequestCallCount += 1
        return try await singlePullRequestHandler(owner, repo, number, currentUserLogin)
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

    /// Composes the per-part handlers the way one `FocusedPullRequest` / `FocusedIssue` query answers.
    package func fetchFocusedTask(_ task: TaskItem, currentUserLogin: String, includeComments: Bool) async throws
        -> FocusedTaskEnrichment
    {
        focusedTaskCallCount += 1
        guard let number = task.number, task.kind == .pullRequest || task.kind == .issue else {
            return FocusedTaskEnrichment()
        }
        let details =
            task.kind == .pullRequest
            ? try await focusedDetailsHandler(task.repoOwner, task.repoName, number) : nil
        return FocusedTaskEnrichment(
            actors: try await focusedActorsHandler(task, currentUserLogin),
            pullRequest: details,
            recentComments: includeComments
                ? try await recentCommentsHandler(task.repoOwner, task.repoName, number) : []
        )
    }

    package func fetchAvatarData(url: URL) async throws -> Data {
        try await avatarDataHandler(url)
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
