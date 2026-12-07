import Foundation
public import GitHubAPI

/// Offline `HTTPTransport` for tests and `--uitesting` launches. Records every request, then answers from
/// a handler, a queue of canned results, or one fixed response.
public actor FakeHTTPTransport: HTTPTransport {
    public typealias Handler = @Sendable (HTTPRequest) throws -> HTTPResponse

    private var queue: [Result<HTTPResponse, any Error>]
    private let fallback: Handler
    public private(set) var requests: [HTTPRequest] = []

    /// Answers every request with `handler` (e.g. routing on method and path).
    public init(handler: @escaping Handler) {
        self.queue = []
        self.fallback = handler
    }

    /// Returns `results` in order, then HTTP 500 once the queue is exhausted.
    public init(results: [Result<HTTPResponse, any Error>]) {
        self.queue = results
        self.fallback = { _ in HTTPResponse(statusCode: 500) }
    }

    /// Returns `responses` in order, then HTTP 500 once the queue is exhausted.
    public init(responses: [HTTPResponse]) {
        self.init(results: responses.map { .success($0) })
    }

    /// Returns `response` for every request.
    public init(response: HTTPResponse = HTTPResponse(statusCode: 200)) {
        self.queue = []
        self.fallback = { _ in response }
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        if !queue.isEmpty {
            return try queue.removeFirst().get()
        }
        return try fallback(request)
    }
}
