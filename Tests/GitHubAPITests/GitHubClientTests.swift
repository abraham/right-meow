import Domain
import Foundation
import GitHubAPI
import TestSupport
import Testing

@Suite("GitHubClient facade")
struct GitHubClientTests {
    @Test("GitHubClient runs off-main without hitting live network")
    func clientRunsOffMain() async throws {
        let client = GitHubClient(
            transport: FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data("[]".utf8))),
            clientID: "test-client"
        )
        let orgs = try await client.fetchOrganizations(token: "test-token")
        #expect(orgs.isEmpty)
    }
}
