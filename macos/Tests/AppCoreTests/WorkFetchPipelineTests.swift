import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage
import TestSupport
import Testing

/// Scripted GitHub: every work search answers from its slice's nodes, and `nodes(ids:)` answers by node ID.
private final class ScriptedGitHub: @unchecked Sendable {
    struct Node {
        var json: String
        var slices: Set<String>
    }

    static let searchAliases = [
        "authoredPRs", "assignedPRs", "reviewRequestedPRs", "assignedIssues", "mentionedItems", "namespaceItems",
    ]

    private let lock = NSLock()
    private var nodes: [String: Node] = [:]

    func set(_ id: String, slices: Set<String>, json: String) {
        lock.withLock { nodes[id] = Node(json: json, slices: slices) }
    }

    func respond(to request: HTTPRequest) -> HTTPResponse {
        let path = request.url.path
        if request.method == "GET", path.hasSuffix("/agents/tasks") {
            return HTTPResponse(statusCode: 200, body: Data(#"{"tasks":[]}"#.utf8))
        }
        guard request.method == "POST", path.hasSuffix("/graphql") else {
            return HTTPResponse(statusCode: 200, body: Data("[]".utf8))
        }
        let query = Self.query(of: request)
        let snapshot = lock.withLock { nodes }
        if let ids = Self.requestedIDs(in: query) {
            let found = ids.compactMap { snapshot[$0]?.json }
            return Self.ok(#"{"nodes":[\#(found.joined(separator: ","))]}"#)
        }
        let aliases = Self.searchAliases.map { alias in
            let members = snapshot.values.filter { $0.slices.contains(alias) }.map(\.json)
            return
                #""\#(alias)":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[\#(members.joined(separator: ","))]}"#
        }
        return Self.ok("{\(aliases.joined(separator: ","))}")
    }

    private static func ok(_ data: String) -> HTTPResponse {
        let body =
            #"{"data":{"rateLimit":{"cost":1,"remaining":4990,"resetAt":"2026-12-06T13:00:00Z"},"#
            + data.dropFirst() + "}"
        return HTTPResponse(statusCode: 200, body: Data(body.utf8))
    }

    static func query(of request: HTTPRequest) -> String {
        let payload = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any]
        return payload?["query"] as? String ?? ""
    }

    static func requestedIDs(in query: String) -> [String]? {
        guard
            let open = query.range(of: "nodes(ids: ["),
            let close = query.range(of: "]", range: open.upperBound..<query.endIndex)
        else { return nil }
        return query[open.upperBound..<close.lowerBound]
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) }
    }

    static func pullRequest(
        _ number: Int,
        repo: String = "right-meow",
        author: String = "abraham",
        title: String? = nil,
        checks: String = "SUCCESS",
        failing: Int = 0,
        reviewDecision: String? = nil,
        directReviewer: String? = nil,
        updatedAt: String = "2026-12-06T11:50:00Z"
    ) -> String {
        let reviewer = directReviewer.map { #"{"requestedReviewer":{"__typename":"User","login":"\#($0)"}}"# } ?? ""
        return """
            {"__typename":"PullRequest","id":"PR_\(number)","number":\(number),"title":"\(title ?? "PR \(number)")",
             "url":"https://github.com/abraham/\(repo)/pull/\(number)","state":"OPEN","isDraft":false,
             "updatedAt":"\(updatedAt)","additions":10,"deletions":2,
             "repository":{"name":"\(repo)","owner":{"login":"abraham"}},
             "author":{"login":"\(author)","__typename":"User"},
             "mergeable":"MERGEABLE","mergeStateStatus":"CLEAN",
             "reviewDecision":\(reviewDecision.map { "\"\($0)\"" } ?? "null"),
             "reviewRequests":{"nodes":[\(reviewer)]},
             "commits":{"nodes":[{"commit":{"statusCheckRollup":{"state":"\(checks)","contexts":{
               "checkRunCountsByState":[{"state":"FAILURE","count":\(failing)}],"statusContextCountsByState":[]}}}}]},
             "reviewThreads":{"nodes":[]},"comments":{"nodes":[]}}
            """
    }

    static func issue(_ number: Int, labels: [String] = [], updatedAt: String = "2026-12-06T11:40:00Z") -> String {
        let labelNodes = labels.map { #"{"name":"\#($0)"}"# }.joined(separator: ",")
        return """
            {"__typename":"Issue","id":"I_\(number)","number":\(number),"title":"Issue \(number)",
             "url":"https://github.com/abraham/right-meow/issues/\(number)","state":"OPEN","updatedAt":"\(updatedAt)",
             "repository":{"name":"right-meow","owner":{"login":"abraham"}},
             "author":{"login":"sara","__typename":"User"},"issueType":null,
             "labels":{"nodes":[\(labelNodes)]},"parent":null,"comments":{"nodes":[]}}
            """
    }
}

@Suite("Discover → plan → hydrate work pipeline")
struct WorkFetchPipelineTests {
    private let scope = WorkspaceScope.personal(ownerLogin: "abraham")

    private func seed(_ github: ScriptedGitHub) {
        github.set(
            "PR_1", slices: ["authoredPRs", "assignedPRs"],
            json: ScriptedGitHub.pullRequest(1, checks: "FAILURE", failing: 2))
        github.set(
            "PR_2", slices: ["reviewRequestedPRs"],
            json: ScriptedGitHub.pullRequest(2, author: "sara", directReviewer: "abraham"))
        github.set(
            "PR_3", slices: ["authoredPRs"], json: ScriptedGitHub.pullRequest(3, reviewDecision: "APPROVED"))
        github.set("I_4", slices: ["assignedIssues"], json: ScriptedGitHub.issue(4, labels: ["bug"]))
        github.set(
            "PR_5", slices: ["mentionedItems", "reviewRequestedPRs"],
            json: ScriptedGitHub.pullRequest(5, repo: "other", author: "bob", reviewDecision: "REVIEW_REQUIRED"))
        github.set("I_6", slices: ["namespaceItems"], json: ScriptedGitHub.issue(6))
    }

    private func graphQLQueries(_ transport: FakeHTTPTransport, from start: Int) async -> [String] {
        await transport.requests.dropFirst(start)
            .filter { $0.method == "POST" && $0.url.path.hasSuffix("/graphql") }
            .map(ScriptedGitHub.query(of:))
    }

    private func hydratedIDs(_ queries: [String]) -> [Set<String>] {
        queries.filter { $0.contains("query WorkHydration") }.compactMap { ScriptedGitHub.requestedIDs(in: $0) }
            .map(Set.init)
    }

    @Test("Discover + hydrate ranks exactly like the legacy full-field searches, then refetches only what changed")
    func pipelineMatchesLegacyAndStaysIncremental() async throws {
        let github = ScriptedGitHub()
        seed(github)
        let clock = TestClock()
        let transport = FakeHTTPTransport(handler: { github.respond(to: $0) })
        let executor = GitHubRequestExecutor(
            transport: transport, rateLimitTracker: RateLimitTracker(), tokenProvider: { "token" }, sleep: { _ in },
            now: { clock.now() })
        let syncClient = GitHubSyncClient(executor: executor, now: { clock.now() })

        // Golden: the legacy searches applied per slice, read back, and ranked.
        let legacyDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let batch = try await syncClient.fetchWorkspaceWork(scope: scope, currentUserLogin: "abraham")
        let legacySlices: [(SourceKind, [TaskItem])] = [
            (.authoredPR, batch.authoredPRs), (.assignedPR, batch.assignedPRs),
            (.reviewRequested, batch.reviewRequestedPRs), (.assignedIssue, batch.assignedIssues),
            (.mention, batch.mentionedItems), (.ownedRepo, batch.namespaceItems),
        ]
        for (kind, items) in legacySlices {
            try await legacyDB.applySourceSync(
                accountLogin: "abraham", scope: scope, sourceKind: kind, items: items,
                syncMeta: SourceSyncMetadata(
                    status: .ok, attemptedAt: clock.now(), succeededAt: clock.now(), httpStatus: 200, pagesFetched: 1,
                    isTruncated: false))
        }
        let legacyItems = TaskDeduplicator().deduplicate(try await legacyDB.loadWorkspaceSnapshot(scope: scope).items)
        let golden = RuleBasedPrioritizer().rank(
            items: legacyItems,
            context: RankingContext(currentUserLogin: "abraham", scope: scope, now: clock.now()),
            policy: .balanced
        )
        #expect(golden.count == 6)

        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.pipeline.\(UUID().uuidString)")
        await prefs.resetToDefaults()
        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient, cacheStore: cacheDB, validatorStore: cacheDB, userStateStore: userDB,
            preferencesStore: prefs, now: { clock.now() })

        // Cold start hydrates every discovered node.
        var start = await transport.requests.count
        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()
        guard case .success(let queue, _) = await coordinator.currentState().loadState else {
            Issue.record("Expected a ranked queue after the first sync")
            return
        }
        #expect(queue.rankedTasks.map(\.item.canonicalID) == golden.map(\.item.canonicalID))
        #expect(queue.rankedTasks.map(\.primarySignalID) == golden.map(\.primarySignalID))
        #expect(queue.rankedTasks.map(\.finalScore) == golden.map(\.finalScore))
        #expect(
            hydratedIDs(await graphQLQueries(transport, from: start)).reduce(into: Set()) { $0.formUnion($1) }
                == ["PR_1", "PR_2", "PR_3", "I_4", "PR_5", "I_6"])

        // Steady state: nothing changed and every TTL is fresh, so a sync is discovery only (one request per search).
        clock.advance(by: 30)
        start = await transport.requests.count
        await coordinator.refresh(trigger: .background)
        await coordinator.waitForActiveSync()
        // Focused-card enrichment (`Focused…Actors`) runs on its own schedule and isn't part of the work sync.
        var queries = await graphQLQueries(transport, from: start).filter { !$0.contains("query Focused") }
        let operations = queries.map { $0.split(separator: " ").dropFirst().first.map(String.init) ?? "" }
        #expect(queries.count <= 6, "\(operations)")
        #expect(queries.allSatisfy { $0.contains("query WorkspaceDiscovery") }, "\(operations)")

        // A bumped updatedAt refetches only that node (here: renamed, and a new commit restarted CI).
        github.set(
            "PR_3", slices: ["authoredPRs"],
            json: ScriptedGitHub.pullRequest(
                3, title: "Renamed", checks: "PENDING", reviewDecision: "APPROVED", updatedAt: "2026-12-06T12:00:20Z"))
        clock.advance(by: 15)
        start = await transport.requests.count
        await coordinator.refresh(trigger: .background)
        await coordinator.waitForActiveSync()
        queries = await graphQLQueries(transport, from: start)
        #expect(hydratedIDs(queries) == [["PR_3"]])
        guard case .success(let renamedQueue, _) = await coordinator.currentState().loadState,
            let focused = renamedQueue.focusedTask?.item
        else {
            Issue.record("Expected a focused task")
            return
        }
        #expect(renamedQueue.rankedTasks.first { $0.item.number == 3 }?.item.title == "Renamed")
        let focusedNodeID = "\(focused.kind == .pullRequest ? "PR" : "I")_\(focused.number ?? 0)"

        // §7 TTLs: two minutes on, the focused card (every sync) and the viewer's PR with pending checks refresh; the
        // other viewer PRs (10 min), review requests and mentions (15 min), and issues (10 min) stay cached.
        clock.advance(by: 115)
        start = await transport.requests.count
        await coordinator.refresh(trigger: .background)
        await coordinator.waitForActiveSync()
        queries = await graphQLQueries(transport, from: start)
        #expect(hydratedIDs(queries).reduce(into: Set()) { $0.formUnion($1) } == ["PR_3", focusedNodeID])

        // Between full syncs the scheduler runs a volatile-only refresh: no discovery searches, same due nodes.
        clock.advance(by: 115)
        let due = try #require(await coordinator.nextVolatileRefreshDate())
        #expect(due <= clock.now())
        start = await transport.requests.count
        await coordinator.refreshVolatile()
        queries = await graphQLQueries(transport, from: start).filter { !$0.contains("query Focused") }
        #expect(!queries.contains { $0.contains("query WorkspaceDiscovery") })
        #expect(hydratedIDs(queries).reduce(into: Set()) { $0.formUnion($1) } == ["PR_3", focusedNodeID])

        // An Event Streams check-suite event is one `nodes(ids:)` request for that PR's volatile fields only.
        github.set(
            "PR_1", slices: ["authoredPRs", "assignedPRs"],
            json: ScriptedGitHub.pullRequest(1, title: "Not refetched"))
        start = await transport.requests.count
        await coordinator.refreshPullRequest(
            owner: "abraham", repo: "right-meow", number: 1, canonicalID: TaskCanonicalID("pr:abraham/right-meow#1"),
            eventTypes: [.pullRequestCheckSuiteStatusChanged])
        queries = await graphQLQueries(transport, from: start).filter { !$0.contains("query Focused") }
        #expect(queries.count == 1)
        #expect(hydratedIDs(queries) == [["PR_1"]])
        #expect(!(queries.first ?? "").contains("title"))
        if case .success(let queue, _) = await coordinator.currentState().loadState {
            let pr1 = queue.rankedTasks.first { $0.item.number == 1 }?.item
            #expect(pr1?.prHealth?.checksState == .known(.passing))
            #expect(pr1?.title == "PR 1")
        }

        await prefs.resetToDefaults()
    }
}
