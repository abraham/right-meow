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
    private let onCancel: (@Sendable () -> Void)?

    package init(
        statusCode: Int,
        headers: [String: String] = [:],
        chunks: AsyncThrowingStream<Data, any Error>,
        onCancel: (@Sendable () -> Void)? = nil
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.chunks = chunks
        self.onCancel = onCancel
    }

    /// Cancels the underlying streaming transport task and closes the chunk stream.
    package func cancel() {
        onCancel?()
    }
}

package protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

package protocol HTTPStreamingTransport: Sendable {
    func openStream(_ request: HTTPRequest) async throws -> HTTPStreamResponse
}

package final class URLSessionHTTPTransport: HTTPTransport, HTTPStreamingTransport {
    package static func makeDefaultSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        return config
    }

    private static let defaultSession = URLSession(configuration: makeDefaultSessionConfiguration())

    private static let defaultStreamingSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60 * 60 * 24 * 7
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    private let session: URLSession
    private let streamingSession: URLSession

    package init(
        session: URLSession? = nil,
        streamingSession: URLSession? = nil
    ) {
        self.session = session ?? Self.defaultSession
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
        let (chunks, continuation) = AsyncThrowingStream.makeStream(
            of: Data.self,
            throwing: (any Error).self,
            bufferingPolicy: .bufferingOldest(64)
        )
        let task = Task {
            do {
                var buffer = Data()
                buffer.reserveCapacity(1024)
                for try await byte in asyncBytes {
                    buffer.append(byte)
                    // Flush on LF (handling both LF and CRLF in one chunk) or at 4 KiB so SSE frames arrive promptly.
                    if byte == 0x0A || buffer.count >= 4096 {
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
        return HTTPStreamResponse(
            statusCode: http.statusCode,
            headers: Self.headerMap(from: http),
            chunks: chunks,
            onCancel: {
                task.cancel()
                continuation.finish()
            }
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
