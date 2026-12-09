import Foundation
package import GitHubAPI

/// Offline `HTTPTransport` for tests and `--uitesting` launches. Records every request, then answers from
/// a handler, a queue of canned results, or one fixed response.
package actor FakeHTTPTransport: HTTPTransport {
    package typealias Handler = @Sendable (HTTPRequest) throws -> HTTPResponse

    private var queue: [Result<HTTPResponse, any Error>]
    private let fallback: Handler
    package private(set) var requests: [HTTPRequest] = []

    /// Answers every request with `handler` (e.g. routing on method and path).
    package init(handler: @escaping Handler) {
        self.queue = []
        self.fallback = handler
    }

    /// Returns `results` in order, then HTTP 500 once the queue is exhausted.
    package init(results: [Result<HTTPResponse, any Error>]) {
        self.queue = results
        self.fallback = { _ in HTTPResponse(statusCode: 500) }
    }

    /// Returns `responses` in order, then HTTP 500 once the queue is exhausted.
    package init(responses: [HTTPResponse]) {
        self.init(results: responses.map { .success($0) })
    }

    /// Returns `response` for every request.
    package init(response: HTTPResponse = HTTPResponse(statusCode: 200)) {
        self.queue = []
        self.fallback = { _ in response }
    }

    package func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        if !queue.isEmpty {
            return try queue.removeFirst().get()
        }
        return try fallback(request)
    }
}
