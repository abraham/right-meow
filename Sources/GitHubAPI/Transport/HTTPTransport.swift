import Domain
package import Foundation

package struct HTTPRequest: Equatable, Sendable {
    package let method: String
    package let url: URL
    package let headers: [String: String]
    package let body: Data?

    package init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

package struct HTTPResponse: Equatable, Sendable {
    package let statusCode: Int
    package let headers: [String: String]
    package let body: Data

    package init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }
}

package struct HTTPStreamResponse: Sendable {
    package let statusCode: Int
    package let headers: [String: String]
    package let chunks: AsyncThrowingStream<Data, any Error>

    package init(
        statusCode: Int,
        headers: [String: String] = [:],
        chunks: AsyncThrowingStream<Data, any Error>
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.chunks = chunks
    }
}

package protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

package protocol HTTPStreamingTransport: Sendable {
    func openStream(_ request: HTTPRequest) async throws -> HTTPStreamResponse
}

package final class URLSessionHTTPTransport: HTTPTransport, HTTPStreamingTransport {
    private static let defaultStreamingSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60 * 60 * 24 * 7
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private let session: URLSession
    private let streamingSession: URLSession

    package init(
        session: URLSession = .shared,
        streamingSession: URLSession? = nil
    ) {
        self.session = session
        self.streamingSession = streamingSession ?? Self.defaultStreamingSession
    }

    package func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        assertNotMainThread()
        let urlRequest = Self.makeURLRequest(from: request)
        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw GitHubAPIError.network(code: -1, message: "Non-HTTP response received.")
        }
        return HTTPResponse(
            statusCode: http.statusCode,
            headers: Self.headerMap(from: http),
            body: data
        )
    }

    package func openStream(_ request: HTTPRequest) async throws -> HTTPStreamResponse {
        assertNotMainThread()
        let urlRequest = Self.makeURLRequest(from: request)
        let (asyncBytes, response) = try await streamingSession.bytes(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw GitHubAPIError.network(code: -1, message: "Non-HTTP response received.")
        }
        let chunks = AsyncThrowingStream<Data, any Error> { continuation in
            let task = Task {
                do {
                    var buffer = Data()
                    buffer.reserveCapacity(1024)
                    for try await byte in asyncBytes {
                        buffer.append(byte)
                        // Flush on line endings so SSE frames are delivered immediately without waiting for buffer fill.
                        if byte == 0x0A || byte == 0x0D || buffer.count >= 4096 {
                            continuation.yield(buffer)
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !buffer.isEmpty {
                        continuation.yield(buffer)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
        return HTTPStreamResponse(
            statusCode: http.statusCode,
            headers: Self.headerMap(from: http),
            chunks: chunks
        )
    }

    private static func makeURLRequest(from request: HTTPRequest) -> URLRequest {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        return urlRequest
    }

    private static func headerMap(from http: HTTPURLResponse) -> [String: String] {
        var map: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let k = key as? String, let v = value as? String {
                map[k] = v
            }
        }
        return map
    }
}
