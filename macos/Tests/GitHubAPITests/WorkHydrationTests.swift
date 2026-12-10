import Domain
import Foundation
import GitHubAPI
import TestSupport
import Testing

@Suite("Work discovery and hydration")
struct WorkHydrationTests {
    private func makeClient(_ transport: FakeHTTPTransport) -> GitHubSyncClient {
        let now = Date(timeIntervalSince1970: 1_796_558_400)
        let executor = GitHubRequestExecutor(
            transport: transport, rateLimitTracker: RateLimitTracker(), tokenProvider: { "token" }, sleep: { _ in },
            now: { now })
        return GitHubSyncClient(executor: executor, now: { now })
    }

    private static func query(of request: HTTPRequest) -> String {
        let payload = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any]
        return payload?["query"] as? String ?? ""
    }

    private static func requestedIDs(_ query: String) -> [String] {
        guard
            let open = query.range(of: "nodes(ids: ["),
            let close = query.range(of: "]", range: open.upperBound..<query.endIndex)
        else { return [] }
        return query[open.upperBound..<close.lowerBound].split(separator: ",")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) }
    }

    private static func issueJSON(_ number: Int) -> String {
        """
        {"__typename":"Issue","id":"I_\(number)","number":\(number),"title":"Issue \(number)",
         "url":"https://github.com/acme/api/issues/\(number)","state":"OPEN","updatedAt":"2026-12-06T11:00:00Z",
         "repository":{"name":"api","owner":{"login":"acme"}},"author":{"login":"sara","__typename":"User"},
         "labels":{"nodes":[]},"comments":{"nodes":[]}}
        """
    }

    @Test(
        "Discovery searches select identity only; review-request sources are looked up once per new or changed PR"
    )
    func discoveryMapsIdentityAndResolvesReviewSources() async throws {
        let updatedAt = Updated(value: "2026-12-06T11:00:00Z")
        let transport = FakeHTTPTransport(handler: { request in
            let query = Self.query(of: request)
            if query.contains("query ReviewRequestSources") {
                #expect(Self.requestedIDs(query) == ["PR_7"])
                let body = """
                    {"data":{"nodes":[{"__typename":"PullRequest","id":"PR_7","reviewRequests":{"nodes":[
                      {"requestedReviewer":{"__typename":"Team","slug":"platform"}}]}}]}}
                    """
                return HTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
            #expect(query.contains("query WorkspaceDiscovery"))
            for field in ["statusCheckRollup", "labels", "reviewRequests", "title"] {
                #expect(!query.contains(field), "discovery must not select \(field)")
            }
            guard query.contains("reviewRequestedPRs:") else {
                return HTTPResponse(statusCode: 200, body: Data(#"{"data":{}}"#.utf8))
            }
            let body = """
                {"data":{"reviewRequestedPRs":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[
                  {"__typename":"PullRequest","id":"PR_7","number":7,"state":"OPEN","isDraft":true,
                   "updatedAt":"\(updatedAt.value)","repository":{"name":"api","owner":{"login":"acme"}}}]}}}
                """
            return HTTPResponse(statusCode: 200, body: Data(body.utf8))
        })
        let client = makeClient(transport)

        let discovery = try await client.discoverWork(scope: .organization(login: "acme"), currentUserLogin: "abraham")

        let node = try #require(discovery.nodesBySlice[.reviewRequested]?.first)
        #expect(node.canonicalID == TaskCanonicalID("pr:acme/api#7"))
        #expect(node.nodeID == "PR_7")
        #expect(node.kind == .pullRequest)
        #expect(node.isDraft)
        #expect(node.sources == [.reviewRequestedViaTeam(teamSlug: "platform")])
        #expect(discovery.partialErrors.isEmpty)

        // Unchanged next sync: cached sources, no lookup.
        let lookups = { await transport.requests.filter { Self.query(of: $0).contains("ReviewRequestSources") }.count }
        #expect(await lookups() == 1)
        let again = try await client.discoverWork(scope: .organization(login: "acme"), currentUserLogin: "abraham")
        #expect(again.nodesBySlice[.reviewRequested]?.first?.sources == [.reviewRequestedViaTeam(teamSlug: "platform")])
        #expect(await lookups() == 1)
    }

    @Test("A hydration batch that times out is split in half and both halves still hydrate")
    func timedOutBatchSplits() async throws {
        let transport = FakeHTTPTransport(handler: { request in
            let ids = Self.requestedIDs(Self.query(of: request))
            guard ids.count < 4 else { return HTTPResponse(statusCode: 502, body: Data("{}".utf8)) }
            let nodes = ids.compactMap { Int($0.dropFirst(2)) }.map(Self.issueJSON).joined(separator: ",")
            return HTTPResponse(statusCode: 200, body: Data(#"{"data":{"nodes":[\#(nodes)]}}"#.utf8))
        })
        let requests = (1...8).map { number in
            WorkHydrationRequest(
                canonicalID: TaskCanonicalID("issue:acme/api#\(number)"), nodeID: "I_\(number)", kind: .issue,
                slices: [.assignedIssue], tiers: [.content, .volatile, .slowMetadata])
        }
        let batches = BatchRecorder()

        let result = try await makeClient(transport).hydrateWork(requests, currentUserLogin: "abraham") {
            await batches.append($0)
        }

        #expect(result.hydratedCount == 8)
        #expect(result.partialErrors.isEmpty)
        let recorded = await batches.batches
        #expect(Set(recorded.flatMap(\.items).compactMap(\.number)) == Set(1...8))
        #expect(recorded.map(\.remainingRequestCount).min() == 0)
        // Every batch that timed out (4+ nodes) was split instead of retried at the same size.
        let sent = await transport.requests.map { Self.requestedIDs(Self.query(of: $0)) }
        let timedOut = sent.filter { $0.count >= 4 }
        #expect(!timedOut.isEmpty)
        #expect(Set(timedOut.map { $0.joined(separator: ",") }).count == timedOut.count)
        #expect(sent.filter { $0.count < 4 }.count == 2 * timedOut.count)
        #expect(result.requestCount == sent.count)
    }
}

private actor BatchRecorder {
    private(set) var batches: [WorkHydrationBatch] = []

    func append(_ batch: WorkHydrationBatch) {
        batches.append(batch)
    }
}

private final class Updated: Sendable {
    let value: String

    init(value: String) {
        self.value = value
    }
}
