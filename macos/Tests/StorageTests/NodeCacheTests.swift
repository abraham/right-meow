import Domain
import Foundation
import Storage
import Testing

@Suite("Normalized node cache (nodes, node_memberships, node_ancestors)")
struct NodeCacheTests {
    private let account = "abraham"
    private let scope = WorkspaceScope.organization(login: "acme")
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeDatabase() async throws -> GitHubCacheDatabase {
        try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
    }

    private func prID(_ number: Int) -> TaskCanonicalID {
        TaskCanonicalID("pr:acme/api#\(number)")
    }

    private func identity(_ number: Int, updatedAt: Date? = nil) -> NodeIdentity {
        NodeIdentity(
            canonicalID: prID(number),
            nodeID: "PR_\(number)",
            repoOwner: "acme",
            repoName: "api",
            kind: .pullRequest,
            number: number,
            isOpen: true,
            isDraft: false,
            updatedAt: updatedAt ?? base
        )
    }

    private func pullRequest(
        _ number: Int,
        checks: SignalAvailability<ChecksRollup> = .known(.passing),
        review: SignalAvailability<ReviewDecision> = .known(.approved),
        updatedAt: Date? = nil
    ) -> TaskItem {
        TaskItem(
            canonicalID: prID(number),
            repoOwner: "acme",
            repoName: "api",
            kind: .pullRequest,
            number: number,
            title: "PR \(number)",
            url: URL(string: "https://github.com/acme/api/pull/\(number)")!,
            authorLogin: account,
            sources: [.authoredPR],
            updatedAt: updatedAt ?? base,
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .known(.clean),
                checksState: checks,
                reviewDecision: review,
                hasUnresolvedReviewThreads: .known(false)
            ),
            workflow: WorkflowMetadata(labels: ["backend"], projectStatuses: ["In progress"])
        )
    }

    private func discover(
        _ database: GitHubCacheDatabase,
        _ kind: SourceKind,
        _ numbers: [Int],
        source: TaskSource = .authoredPR,
        truncated: Bool = false,
        updatedAt: Date? = nil
    ) async throws {
        try await database.applyDiscovery(
            accountLogin: account,
            scope: scope,
            sourceKind: kind,
            members: numbers.map { NodeMembership(identity: identity($0, updatedAt: updatedAt), sources: [source]) },
            syncMeta: SourceSyncMetadata(attemptedAt: base, isTruncated: truncated)
        )
    }

    private func hydrate(_ database: GitHubCacheDatabase, _ items: [TaskItem], tiers: Set<FieldTier>) async throws {
        try await database.upsertNodes(
            accountLogin: account, items: items, nodeIDs: [:], tiers: tiers, at: base.addingTimeInterval(60))
    }

    @Test(
        "Discovery replaces slice membership atomically, keeps one node per item, prunes ghosts, and keeps truncated slices"
    )
    func membershipReplacementAndPruning() async throws {
        let database = try await makeDatabase()
        try await discover(database, .authoredPR, [1, 2])
        try await discover(database, .mention, [1], source: .directMention)
        try await hydrate(database, [pullRequest(1), pullRequest(2)], tiers: [.content, .volatile])

        var snapshot = try await database.loadWorkspaceSnapshot(scope: scope)
        #expect(snapshot.items.compactMap(\.number).sorted() == [1, 2])
        #expect(snapshot.items.first { $0.number == 1 }?.sources == [.authoredPR, .directMention])

        // #2 left the authored slice and is in no other slice: its node is deleted.
        try await discover(database, .authoredPR, [1])
        snapshot = try await database.loadWorkspaceSnapshot(scope: scope)
        #expect(snapshot.items.map(\.number) == [1])
        #expect(try await database.nodeFetchStates(canonicalIDs: [prID(2)]).isEmpty)

        // #1 leaves the mention slice but stays authored, so the node and its hydrated fields remain.
        try await discover(database, .mention, [], source: .directMention)
        snapshot = try await database.loadWorkspaceSnapshot(scope: scope)
        #expect(snapshot.items.first?.sources == [.authoredPR])
        #expect(snapshot.items.first?.prHealth?.checksState == .known(.passing))

        // A truncated (partial) page never prunes cached members.
        try await discover(database, .authoredPR, [], truncated: true)
        snapshot = try await database.loadWorkspaceSnapshot(scope: scope)
        #expect(snapshot.items.map(\.number) == [1])

        try await database.purgeAllCachedData()
        #expect(try await database.loadWorkspaceSnapshot(scope: scope).items.isEmpty)
        #expect(try await database.nodeFetchStates(canonicalIDs: [prID(1)]).isEmpty)
    }

    @Test("Tier writes leave other tiers untouched, unfetched tiers read as unknown, and stale content is reported")
    func tierScopedWrites() async throws {
        let database = try await makeDatabase()
        try await discover(database, .authoredPR, [1])
        try await hydrate(database, [pullRequest(1, checks: .known(.failing(count: 2)))], tiers: [.content])

        var item = try #require(try await database.loadWorkspaceSnapshot(scope: scope).items.first)
        #expect(item.title == "PR 1")
        #expect(item.prHealth?.checksState == .unknown(reason: "not_fetched"))
        #expect(item.prHealth?.reviewDecision == .unknown(reason: "not_fetched"))
        #expect(item.workflow?.projectStatuses == [])

        // A volatile write updates checks and the review decision but ignores the item's content fields.
        var laterCI = pullRequest(1, checks: .known(.failing(count: 3)), review: .known(.changesRequested))
        laterCI = TaskItem(
            canonicalID: laterCI.canonicalID, repoOwner: "acme", repoName: "api", kind: .pullRequest, number: 1,
            title: "Renamed", url: laterCI.url, authorLogin: account, sources: [], updatedAt: base,
            prHealth: laterCI.prHealth, workflow: laterCI.workflow)
        try await hydrate(database, [laterCI], tiers: [.volatile, .slowMetadata])
        item = try #require(try await database.loadWorkspaceSnapshot(scope: scope).items.first)
        #expect(item.prHealth?.checksState == .known(.failing(count: 3)))
        #expect(item.prHealth?.reviewDecision == .known(.changesRequested))
        #expect(item.title == "PR 1")
        #expect(item.workflow?.projectStatuses == ["In progress"])

        var state = try #require(try await database.nodeFetchStates(canonicalIDs: [prID(1)])[prID(1)])
        #expect(!state.needsContent)
        #expect(state.fetchedAt[.volatile] != nil)

        // Discovery seeing a newer `updatedAt` marks the cached content stale.
        try await discover(database, .authoredPR, [1], updatedAt: base.addingTimeInterval(300))
        state = try #require(try await database.nodeFetchStates(canonicalIDs: [prID(1)])[prID(1)])
        #expect(state.needsContent)
    }

    @Test("Issue parent chains are stored as links and recomposed into ancestor lists")
    func ancestorChain() async throws {
        let database = try await makeDatabase()
        let epic = TaskCanonicalID("issue:acme/api#10")
        let story = TaskCanonicalID("issue:acme/api#25")
        let task = TaskItem(
            canonicalID: TaskCanonicalID("issue:acme/api#42"),
            repoOwner: "acme",
            repoName: "api",
            kind: .issue,
            number: 42,
            title: "Task",
            url: URL(string: "https://github.com/acme/api/issues/42")!,
            authorLogin: "sara",
            sources: [.assignedIssue],
            updatedAt: base,
            issueMetadata: IssueMetadata(labels: ["bug"], ancestorIssueIDs: [story, epic], openBlockerCount: 1)
        )
        try await database.applyDiscovery(
            accountLogin: account,
            scope: scope,
            sourceKind: .assignedIssue,
            members: [
                NodeMembership(
                    identity: NodeIdentity(
                        canonicalID: task.canonicalID, nodeID: "I_42", repoOwner: "acme", repoName: "api",
                        kind: .issue, number: 42, isOpen: true, isDraft: false, updatedAt: base),
                    sources: [.assignedIssue])
            ],
            syncMeta: SourceSyncMetadata(attemptedAt: base)
        )
        try await hydrate(database, [task], tiers: [.content, .volatile, .slowMetadata])

        let item = try #require(try await database.loadWorkspaceSnapshot(scope: scope).items.first)
        #expect(item.issueMetadata?.ancestorIssueIDs == [story, epic])
        #expect(item.issueMetadata?.openBlockerCount == 1)
        #expect(item.issueMetadata?.labels == ["bug"])
    }

    @Test("Nodes deduplicate with notification and Copilot observations for the same pull request")
    func dedupWithNotificationsAndCopilot() async throws {
        let database = try await makeDatabase()
        try await discover(database, .authoredPR, [7])
        try await hydrate(database, [pullRequest(7, checks: .known(.failing(count: 2)))], tiers: [.content, .volatile])

        let notification = TaskItem(
            canonicalID: prID(7),
            repoOwner: "acme",
            repoName: "api",
            kind: .pullRequest,
            number: 7,
            title: "Notification title",
            url: URL(string: "https://github.com/acme/api/pull/7")!,
            authorLogin: "github",
            sources: [.unreadNotification(reason: .mention), .directMention],
            updatedAt: base.addingTimeInterval(120),
            notificationThreadID: "T1"
        )
        let copilot = TaskItem(
            canonicalID: TaskCanonicalID("copilot:task-1"),
            repoOwner: "acme",
            repoName: "api",
            kind: .copilotSession,
            title: "Copilot cloud agent task",
            url: URL(string: "https://github.com/acme/api/copilot/tasks/task-1")!,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.copilotAgentTask(taskID: "task-1")],
            updatedAt: base,
            copilotState: .waitingForUser,
            linkedPRNumber: 7
        )
        try await database.applySourceSync(
            accountLogin: account, scope: scope, sourceKind: .notifications, items: [notification],
            syncMeta: SourceSyncMetadata(attemptedAt: base))
        try await database.applySourceSync(
            accountLogin: account, scope: scope, sourceKind: .copilotTasks, items: [copilot],
            syncMeta: SourceSyncMetadata(attemptedAt: base))

        let items = try await database.loadWorkspaceSnapshot(scope: scope).items
        #expect(items.count == 1)
        let merged = try #require(items.first)
        #expect(merged.canonicalID == prID(7))
        #expect(merged.title == "PR 7")
        #expect(
            merged.sources == [
                .authoredPR, .unreadNotification(reason: .mention), .directMention,
                .copilotAgentTask(taskID: "task-1"),
            ])
        #expect(merged.notificationThreadID == "T1")
        #expect(merged.copilotState == .waitingForUser)
        #expect(merged.prHealth?.checksState == .known(.failing(count: 2)))
    }
}
