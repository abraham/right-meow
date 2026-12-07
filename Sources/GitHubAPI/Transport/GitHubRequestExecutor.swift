import Domain
package import Foundation

/// Shared authenticated HTTP executor injecting GitHub headers, bounded read retries, rate-limit tracking,
/// SAML SSO detection, and sanitized `APITraceEvent` hooks.
package actor GitHubRequestExecutor {
    package typealias TokenProvider = @Sendable () async -> String?
    package typealias SleepFunction = @Sendable (TimeInterval) async throws -> Void
    package typealias NowFunction = @Sendable () -> Date

    private let transport: any HTTPTransport
    private let rateLimitTracker: RateLimitTracker
    private let tokenProvider: TokenProvider
    private let appVersion: String
    private let apiBaseURL: URL
    private let traceHandler: @Sendable (APITraceEvent) async -> Void
    private let sleep: SleepFunction
    private let now: NowFunction

    package init(
        transport: any HTTPTransport,
        rateLimitTracker: RateLimitTracker = RateLimitTracker(),
        tokenProvider: @escaping TokenProvider,
        appVersion: String = "0.1.0",
        apiBaseURL: URL = URL(string: "https://api.github.com")!,
        traceHandler: @escaping @Sendable (APITraceEvent) async -> Void = { _ in },
        sleep: @escaping SleepFunction = { seconds in
            try await Task.sleep(for: .seconds(seconds))
        },
        now: @escaping NowFunction = Date.init
    ) {
        self.transport = transport
        self.rateLimitTracker = rateLimitTracker
        self.tokenProvider = tokenProvider
        self.appVersion = appVersion
        self.apiBaseURL = apiBaseURL
        self.traceHandler = traceHandler
        self.sleep = sleep
        self.now = now
    }

    package var baseURL: URL { apiBaseURL }

    package func rateLimitSnapshot(for resource: String) async -> RateLimitSnapshot? {
        await rateLimitTracker.snapshot(for: resource)
    }

    package func recordGraphQLRateLimit(cost: Int?, remaining: Int, resetAt: Date?) async {
        await rateLimitTracker.recordGraphQL(cost: cost, remaining: remaining, resetAt: resetAt)
    }

    package func execute(
        method: String,
        url: URL,
        operation: String,
        additionalHeaders: [String: String] = [:],
        body: Data? = nil,
        isIdempotentRead: Bool
    ) async throws -> HTTPResponse {
        assertNotMainThread()
        guard let token = await tokenProvider(), !token.isEmpty else {
            throw GitHubAPIError.unauthorized(message: "Missing GitHub OAuth token.")
        }

        var headers: [String: String] = [
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "Authorization": "Bearer \(token)",
            "User-Agent": "RightMeow/\(appVersion) (macOS)",
        ]
        if body != nil && headers["Content-Type"] == nil {
            headers["Content-Type"] = "application/json"
        }
        for (key, value) in additionalHeaders {
            headers[key] = value
        }

        let request = HTTPRequest(method: method, url: url, headers: headers, body: body)
        let maxAttempts = isIdempotentRead ? 3 : 1
        let retryBackoffs: [TimeInterval] = [0.5, 1.5]

        var lastError: (any Error)?
        for attempt in 1...maxAttempts {
            let start = ContinuousClock.now
            do {
                let response = try await transport.send(request)
                let elapsedMs = Self.elapsedMilliseconds(since: start)
                await rateLimitTracker.recordRESTHeaders(response.headers, now: now())

                let isTransient5xx = [502, 503, 504].contains(response.statusCode)
                if isTransient5xx && attempt < maxAttempts {
                    await emitTrace(
                        method: method,
                        operation: operation,
                        statusCode: response.statusCode,
                        elapsedMs: elapsedMs,
                        errorSummary: "HTTP \(response.statusCode) (retrying)"
                    )
                    try await sleep(retryBackoffs[min(attempt - 1, retryBackoffs.count - 1)])
                    continue
                }

                let httpErrorSummary: String? =
                    response.statusCode >= 400
                    ? Self.httpErrorSummary(for: response)
                    : nil
                await emitTrace(
                    method: method,
                    operation: operation,
                    statusCode: response.statusCode,
                    elapsedMs: elapsedMs,
                    errorSummary: httpErrorSummary
                )

                if response.statusCode == 304 {
                    return response
                }
                try Self.throwIfHTTPFailure(response, path: operation, now: now())
                return response
            } catch is CancellationError {
                throw CancellationError()
            } catch let apiError as GitHubAPIError {
                throw apiError
            } catch {
                let elapsedMs = Self.elapsedMilliseconds(since: start)
                lastError = error
                if isIdempotentRead && attempt < maxAttempts {
                    await emitTrace(
                        method: method,
                        operation: operation,
                        statusCode: nil,
                        elapsedMs: elapsedMs,
                        errorSummary: "\(error.localizedDescription) (retrying)"
                    )
                    try await sleep(retryBackoffs[min(attempt - 1, retryBackoffs.count - 1)])
                    continue
                }
                await emitTrace(
                    method: method,
                    operation: operation,
                    statusCode: nil,
                    elapsedMs: elapsedMs,
                    errorSummary: error.localizedDescription
                )
                throw GitHubAPIError.network(code: -1, message: error.localizedDescription)
            }
        }

        throw GitHubAPIError.network(code: -1, message: lastError?.localizedDescription ?? "Request failed")
    }

    /// Fetches avatar bytes from allowed GitHub HTTPS hosts without sending any `Authorization` header.
    package func fetchPublicImageData(url: URL) async throws -> Data {
        assertNotMainThread()
        guard url.scheme?.lowercased() == "https",
            let host = url.host?.lowercased(),
            host == "avatars.githubusercontent.com"
                || host.hasSuffix(".githubusercontent.com")
                || host == "github.com"
        else {
            throw GitHubAPIError.validationFailed(message: "Disallowed avatar host", details: [])
        }
        let request = HTTPRequest(
            method: "GET",
            url: url,
            headers: ["User-Agent": "RightMeow/\(appVersion) (macOS)"]
        )
        let response = try await transport.send(request)
        guard (200..<300).contains(response.statusCode), !response.body.isEmpty else {
            throw GitHubAPIError.serverError(statusCode: response.statusCode, message: "HTTP \(response.statusCode)")
        }
        return response.body
    }

    private func emitTrace(
        method: String,
        operation: String,
        statusCode: Int?,
        elapsedMs: Int,
        errorSummary: String?
    ) async {
        await traceHandler(
            APITraceEvent(
                timestamp: now(),
                method: method,
                operation: operation,
                statusCode: statusCode,
                wasNotModified: statusCode == 304,
                durationMilliseconds: max(elapsedMs, 0),
                errorSummary: errorSummary
            )
        )
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let dur = start.duration(to: .now)
        return Int(dur.components.seconds * 1000) + Int(dur.components.attoseconds / 1_000_000_000_000_000)
    }

    package static func headerValue(_ name: String, in headers: [String: String]) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    private static func httpErrorSummary(for response: HTTPResponse) -> String {
        if let rawMessage = (try? JSONDecoder().decode(RESTErrorBodyDTO.self, from: response.body))?.message {
            let trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return "HTTP \(response.statusCode): \(trimmed)"
            }
        }
        return "HTTP \(response.statusCode)"
    }

    private static func throwIfHTTPFailure(_ response: HTTPResponse, path: String, now: Date) throws {
        guard response.statusCode >= 400 else { return }
        let message =
            (try? JSONDecoder().decode(RESTErrorBodyDTO.self, from: response.body))?.message
            ?? "HTTP \(response.statusCode)"

        switch response.statusCode {
        case 401:
            throw GitHubAPIError.unauthorized(message: message)
        case 403:
            if let sso = headerValue("X-GitHub-SSO", in: response.headers),
                sso.lowercased().contains("required")
            {
                throw GitHubAPIError.ssoRequired(organization: nil, authorizationURL: parseSSOURL(from: sso))
            }
            let isZeroRemaining = headerValue("X-RateLimit-Remaining", in: response.headers) == "0"
            let hasRetryAfter = headerValue("Retry-After", in: response.headers) != nil
            let isSecondaryMsg = message.lowercased().contains("secondary rate limit")
            if isZeroRemaining || hasRetryAfter || isSecondaryMsg {
                throw GitHubAPIError.rateLimited(
                    resource: headerValue("X-RateLimit-Resource", in: response.headers) ?? "core",
                    resetAt: parseRateLimitReset(headers: response.headers, now: now),
                    isSecondary: hasRetryAfter || isSecondaryMsg
                )
            }
            throw GitHubAPIError.forbidden(message: message, missingScope: nil)
        case 404:
            throw GitHubAPIError.notFound(path: path)
        case 422:
            throw GitHubAPIError.validationFailed(message: message, details: [])
        case 429:
            throw GitHubAPIError.rateLimited(
                resource: headerValue("X-RateLimit-Resource", in: response.headers) ?? "core",
                resetAt: parseRateLimitReset(headers: response.headers, now: now),
                isSecondary: true
            )
        default:
            throw GitHubAPIError.serverError(statusCode: response.statusCode, message: message)
        }
    }

    private static func parseSSOURL(from header: String) -> URL? {
        for segment in header.split(separator: ";") {
            let trimmed = segment.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("url=") {
                return URL(string: String(trimmed.dropFirst(4)))
            }
        }
        return nil
    }

    private static func parseRateLimitReset(headers: [String: String], now: Date) -> Date? {
        if let retryAfter = headerValue("Retry-After", in: headers).flatMap(Double.init) {
            return now.addingTimeInterval(retryAfter)
        }
        if let resetEpoch = headerValue("X-RateLimit-Reset", in: headers).flatMap(Double.init) {
            return Date(timeIntervalSince1970: resetEpoch)
        }
        return nil
    }
}

private struct RESTErrorBodyDTO: Decodable {
    let message: String?
}
