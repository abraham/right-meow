package import Foundation
package import GitHubAPI

/// Offline `HTTPStreamingTransport` for tests and `--uitesting` launches. Records every stream request and
/// returns scripted `HTTPStreamResponse` values (finite chunk lists or live controllable continuations).
package actor FakeHTTPStreamingTransport: HTTPStreamingTransport {
    package typealias Handler = @Sendable (HTTPRequest) async throws -> HTTPStreamResponse

    private var queue: [Result<HTTPStreamResponse, any Error>]
    private let fallback: Handler
    package private(set) var requests: [HTTPRequest] = []

    package init(handler: @escaping Handler) {
        self.queue = []
        self.fallback = handler
    }

    package init(results: [Result<HTTPStreamResponse, any Error>]) {
        self.queue = results
        self.fallback = { _ in Self.makeResponse(statusCode: 500, headers: [:], chunks: []) }
    }

    package init(responses: [HTTPStreamResponse]) {
        self.init(results: responses.map { .success($0) })
    }

    package func openStream(_ request: HTTPRequest) async throws -> HTTPStreamResponse {
        requests.append(request)
        if !queue.isEmpty {
            return try queue.removeFirst().get()
        }
        return try await fallback(request)
    }

    /// Builds a finite `HTTPStreamResponse` that yields `chunks` in order and finishes cleanly.
    package static func makeResponse(
        statusCode: Int = 200,
        headers: [String: String] = ["Content-Type": "text/event-stream"],
        chunks: [Data],
        onCancel: (@Sendable () -> Void)? = nil
    ) -> HTTPStreamResponse {
        let stream = AsyncThrowingStream<Data, any Error> { continuation in
            for chunk in chunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
        return HTTPStreamResponse(statusCode: statusCode, headers: headers, chunks: stream, onCancel: onCancel)
    }

    /// Convenience builder taking UTF-8 string chunks.
    package static func makeTextResponse(
        statusCode: Int = 200,
        headers: [String: String] = ["Content-Type": "text/event-stream"],
        chunks: [String],
        onCancel: (@Sendable () -> Void)? = nil
    ) -> HTTPStreamResponse {
        makeResponse(
            statusCode: statusCode,
            headers: headers,
            chunks: chunks.map { Data($0.utf8) },
            onCancel: onCancel
        )
    }
}
