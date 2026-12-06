import Foundation
import Testing
import Domain
import GitHubAPI

private struct StubHTTPTransport: HTTPTransport {
    let response: HTTPResponse

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        response
    }
}

@Suite("GitHubAPI Scaffold Tests")
struct GitHubAPIScaffoldTests {
    @Test("GitHubClient runs off-main without hitting live network")
    func clientRunsOffMain() async throws {
        let client = GitHubClient(
            transport: StubHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data("[]".utf8))),
            clientID: "test-client"
        )
        let orgs = try await client.fetchOrganizations(token: "test-token")
        #expect(orgs.isEmpty)
    }
}
