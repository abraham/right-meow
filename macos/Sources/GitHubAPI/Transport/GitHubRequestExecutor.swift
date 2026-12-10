import Domain
package import Foundation

/// Shared authenticated HTTP executor injecting GitHub headers, bounded read retries, rate-limit tracking,
/// SAML SSO detection, and sanitized `APITraceEvent` hooks.
package actor GitHubRequestExecutor {
    package typealias TokenProvider = @Sendable () async -> String?
    package typealias SleepFunction = @Sendable (TimeInterval) async throws -> Void
    package typealias NowFunction = @Sendable () -> Date
    package typealias JitterFactorFunction = @Sendable () -> Double

    package static let retryBackoffBaseSeconds: [TimeInterval] = [0.5, 1.5]
    package static let maxRetryAfterSleepSeconds: TimeInterval = 30

    private let transport: any HTTPTransport
    private let streamingTransport: (any HTTPStreamingTransport)?
    private let rateLimitTracker: RateLimitTracker
    private let tokenProvider: TokenProvider
    private let appVersion: String
    private let apiBaseURL: URL
    private let traceHandler: @Sendable (APITraceEvent) async -> Void
    private let sleep: SleepFunction
    private let now: NowFunction
    private let jitterFactor: JitterFactorFunction

    package init(
        transport: any HTTPTransport,
        streamingTransport: (any HTTPStreamingTransport)? = nil,
        rateLimitTracker: RateLimitTracker = RateLimitTracker(),
        tokenProvider: @escaping TokenProvider,
        appVersion: String = AppVersion.fallback,
        apiBaseURL: URL = URL(string: "https://api.github.com")!,
        traceHandler: @escaping @Sendable (APITraceEvent) async -> Void = { _ in },
        sleep: @escaping SleepFunction = { seconds in
            try await Task.sleep(for: .seconds(seconds))
        },
        now: @escaping NowFunction = Date.init,
        jitterFactor: @escaping JitterFactorFunction = { Double.random(in: 0...0.5) }
    ) {
        self.transport = transport
        self.streamingTransport = streamingTransport ?? (transport as? any HTTPStreamingTransport)
        self.rateLimitTracker = rateLimitTracker
        self.tokenProvider = tokenProvider
        self.appVersion = appVersion
        self.apiBaseURL = apiBaseURL
        self.traceHandler = traceHandler
        self.sleep = sleep
        self.now = now
        self.jitterFactor = jitterFactor
    }

    package var baseURL: URL { apiBaseURL }

    package func currentDate() -> Date { now() }

    package func rateLimitSnapshot(for resource: String) async -> RateLimitSnapshot? {
        await rateLimitTracker.snapshot(for: resource)
    }

    package func recordGraphQLRateLimit(cost: Int?, remaining: Int, resetAt: Date?) async {
        await rateLimitTracker.recordGraphQL(cost: cost, remaining: remaining, resetAt: resetAt, now: now())
    }

    package func recordRateLimited(resource: String, resetAt: Date?, isSecondary: Bool) async {
        await rateLimitTracker.recordRateLimited(
            resource: resource,
            resetAt: resetAt,
            isSecondary: isSecondary,
            now: now()
        )
    }

    /// Infers the GitHub rate-limit resource bucket for a request URL before sending it.
    package static func inferredRateLimitResource(for url: URL) -> String {
        let path = url.path.lowercased()
        if path == "/graphql" || path.hasSuffix("/graphql") {
            return "graphql"
        }
        if path == "/search" || path.hasPrefix("/search/") {
            return "search"
        }
        return "core"
    }

    /// Executes one authenticated request without retries or status throwing so specialized clients
    /// (such as Event Streams) can inspect exact HTTP status codes, headers, and structured error bodies.
    package func sendAuthenticated(
        method: String,
        url: URL,
        operation: String,
        additionalHeaders: [String: String] = [:],
        body: Data? = nil
    ) async throws -> HTTPResponse {
        assertNotMainThread()
        let request = try await buildAuthenticatedRequest(
            method: method,
            url: url,
            additionalHeaders: additionalHeaders,
            body: body
        )
        try await enforceRateLimitCooldown(method: method, url: url, operation: operation)
        let start = ContinuousClock.now
        do {
            let response = try await transport.send(request)
            let elapsedMs = Self.elapsedMilliseconds(since: start)
            let currentTime = now()
            await rateLimitTracker.recordRESTHeaders(response.headers, now: currentTime)
            await recordRateLimitCooldownIfNeeded(for: response, now: currentTime)
            let httpErrorSummary: String? =
                response.statusCode >= 400 ? Self.httpErrorSummary(for: response) : nil
            await emitTrace(
                method: method,
                operation: operation,
                statusCode: response.statusCode,
                elapsedMs: elapsedMs,
                errorSummary: httpErrorSummary
            )
            return response
        } catch is CancellationError {
            throw CancellationError()
        } catch let apiError as GitHubAPIError {
            throw apiError
        } catch {
            if Self.isCancellationError(error) {
                throw CancellationError()
            }
            let elapsedMs = Self.elapsedMilliseconds(since: start)
            await emitTrace(
                method: method,
                operation: operation,
                statusCode: nil,
                elapsedMs: elapsedMs,
                errorSummary: error.localizedDescription
            )
            throw Self.mapTransportError(error)
        }
    }

    /// Opens an authenticated streaming HTTP response (e.g. SSE) with rate-limit tracking and tracing.
    package func openAuthenticatedStream(
        method: String,
        url: URL,
        operation: String,
        additionalHeaders: [String: String] = [:]
    ) async throws -> HTTPStreamResponse {
        assertNotMainThread()
        guard let streamingTransport else {
            throw GitHubAPIError.notImplemented("Streaming HTTP transport is not configured.")
        }
        let request = try await buildAuthenticatedRequest(
            method: method,
            url: url,
            additionalHeaders: additionalHeaders,
            body: nil
        )
        try await enforceRateLimitCooldown(method: method, url: url, operation: operation)
        let start = ContinuousClock.now
        do {
            let response = try await streamingTransport.openStream(request)
            let elapsedMs = Self.elapsedMilliseconds(since: start)
            let currentTime = now()
            await rateLimitTracker.recordRESTHeaders(response.headers, now: currentTime)
            await recordStreamRateLimitCooldownIfNeeded(
                statusCode: response.statusCode,
                headers: response.headers,
                now: currentTime
            )
            let httpErrorSummary: String? =
                response.statusCode >= 400 ? "HTTP \(response.statusCode)" : nil
            await emitTrace(
                method: method,
                operation: operation,
                statusCode: response.statusCode,
                elapsedMs: elapsedMs,
                errorSummary: httpErrorSummary
            )
            return response
        } catch is CancellationError {
            throw CancellationError()
        } catch let apiError as GitHubAPIError {
            throw apiError
        } catch {
            if Self.isCancellationError(error) {
                throw CancellationError()
            }
            let elapsedMs = Self.elapsedMilliseconds(since: start)
            await emitTrace(
                method: method,
                operation: operation,
                statusCode: nil,
                elapsedMs: elapsedMs,
                errorSummary: error.localizedDescription
            )
            throw Self.mapTransportError(error)
        }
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
        let request = try await buildAuthenticatedRequest(
            method: method,
            url: url,
            additionalHeaders: additionalHeaders,
            body: body
        )
        try await enforceRateLimitCooldown(method: method, url: url, operation: operation)
        let maxAttempts = isIdempotentRead ? 3 : 1

        var lastError: (any Error)?
        for attempt in 1...maxAttempts {
            let start = ContinuousClock.now
            do {
                let response = try await transport.send(request)
                let elapsedMs = Self.elapsedMilliseconds(since: start)
                let currentTime = now()
                await rateLimitTracker.recordRESTHeaders(response.headers, now: currentTime)

                let isTransient5xx = [502, 503, 504].contains(response.statusCode)
                let retryAfterSeconds: TimeInterval? =
                    response.statusCode == 503
                    ? Self.parseRetryAfterSeconds(headers: response.headers, now: currentTime)
                    : nil
                let canRetry5xx =
                    isTransient5xx
                    && attempt < maxAttempts
                    && (retryAfterSeconds.map { $0 <= Self.maxRetryAfterSleepSeconds } ?? true)
                if canRetry5xx {
                    let delay = computeRetryDelay(attempt: attempt, retryAfter: retryAfterSeconds)
                    await emitTrace(
                        method: method,
                        operation: operation,
                        statusCode: response.statusCode,
                        elapsedMs: elapsedMs,
                        errorSummary: "HTTP \(response.statusCode) (retrying)"
                    )
                    try await sleep(delay)
                    continue
                }

                let httpErrorSummary: String? =
                    response.statusCode >= 400
                    ? Self.httpErrorSummary(for: response)
                    : nil
                let detail: String? =
                    response.statusCode == 200 && url.lastPathComponent == "graphql"
                    ? GraphQLTraceMetrics.summary(of: response.body)
                    : nil
                await emitTrace(
                    method: method,
                    operation: operation,
                    statusCode: response.statusCode,
                    elapsedMs: elapsedMs,
                    errorSummary: httpErrorSummary,
                    detail: detail
                )

                if response.statusCode == 304 {
                    return response
                }
                do {
                    try Self.throwIfHTTPFailure(response, path: operation, now: currentTime)
                } catch let apiError as GitHubAPIError {
                    if case .rateLimited(let resource, let resetAt, let isSecondary) = apiError {
                        await rateLimitTracker.recordRateLimited(
                            resource: resource,
                            resetAt: resetAt,
                            isSecondary: isSecondary,
                            now: currentTime
                        )
                    }
                    throw apiError
                }
                return response
            } catch is CancellationError {
                throw CancellationError()
            } catch let apiError as GitHubAPIError {
                throw apiError
            } catch {
                if Self.isCancellationError(error) {
                    throw CancellationError()
                }
                let elapsedMs = Self.elapsedMilliseconds(since: start)
                lastError = error
                if isIdempotentRead && attempt < maxAttempts && Self.isTransientTransportError(error) {
                    let delay = computeRetryDelay(attempt: attempt, retryAfter: nil)
                    await emitTrace(
                        method: method,
                        operation: operation,
                        statusCode: nil,
                        elapsedMs: elapsedMs,
                        errorSummary: "\(error.localizedDescription) (retrying)"
                    )
                    try await sleep(delay)
                    continue
                }
                await emitTrace(
                    method: method,
                    operation: operation,
                    statusCode: nil,
                    elapsedMs: elapsedMs,
                    errorSummary: error.localizedDescription
                )
                throw Self.mapTransportError(error)
            }
        }

        if let lastError {
            throw Self.mapTransportError(lastError)
        }
        throw GitHubAPIError.network(code: -1, message: "Request failed")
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

    private func computeRetryDelay(attempt: Int, retryAfter: TimeInterval?) -> TimeInterval {
        let base = Self.retryBackoffBaseSeconds[min(attempt - 1, Self.retryBackoffBaseSeconds.count - 1)]
        let effectiveBase = max(base, retryAfter ?? 0)
        let jitter = max(jitterFactor(), 0)
        return effectiveBase * (1.0 + jitter)
    }

    static func isTransientTransportError(_ error: any Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut,
            .cannotFindHost,
            .cannotConnectToHost,
            .networkConnectionLost,
            .dnsLookupFailed,
            .resourceUnavailable:
            return true
        default:
            return false
        }
    }

    static func isCancellationError(_ error: any Error) -> Bool {
        if error is CancellationError || Task.isCancelled {
            return true
        }
        return (error as? URLError)?.code == .cancelled
    }

    static func mapTransportError(_ error: any Error) -> GitHubAPIError {
        if let urlError = error as? URLError {
            return .network(code: urlError.errorCode, message: urlError.localizedDescription)
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return .network(code: nsError.code, message: error.localizedDescription)
        }
        return .network(code: -1, message: error.localizedDescription)
    }

    private func enforceRateLimitCooldown(method: String, url: URL, operation: String) async throws {
        let resource = Self.inferredRateLimitResource(for: url)
        guard let cooldown = await rateLimitTracker.activeCooldown(for: resource, now: now()) else {
            return
        }
        await emitTrace(
            method: method,
            operation: operation,
            statusCode: 429,
            elapsedMs: 0,
            errorSummary: "Rate-limit cooldown active for \(cooldown.resource)"
        )
        throw GitHubAPIError.rateLimited(
            resource: cooldown.resource,
            resetAt: cooldown.reportedResetAt,
            isSecondary: cooldown.isSecondary
        )
    }

    private func recordRateLimitCooldownIfNeeded(for response: HTTPResponse, now: Date) async {
        guard response.statusCode == 429 || response.statusCode == 403 else { return }
        if response.statusCode == 403,
            let sso = Self.headerValue("X-GitHub-SSO", in: response.headers),
            sso.lowercased().contains("required")
        {
            return
        }
        let message = Self.decodeRESTErrorBody(from: response.body)?.message ?? ""
        let isZeroRemaining = Self.headerValue("X-RateLimit-Remaining", in: response.headers) == "0"
        let hasRetryAfter = Self.headerValue("Retry-After", in: response.headers) != nil
        let isSecondaryMsg = message.lowercased().contains("secondary rate limit")
        guard response.statusCode == 429 || isZeroRemaining || hasRetryAfter || isSecondaryMsg else {
            return
        }
        let resource = Self.headerValue("X-RateLimit-Resource", in: response.headers) ?? "core"
        let resetAt = Self.parseRateLimitReset(headers: response.headers, now: now)
        await rateLimitTracker.recordRateLimited(
            resource: resource,
            resetAt: resetAt,
            isSecondary: response.statusCode == 429 || hasRetryAfter || isSecondaryMsg,
            now: now
        )
    }

    private func recordStreamRateLimitCooldownIfNeeded(
        statusCode: Int,
        headers: [String: String],
        now: Date
    ) async {
        guard statusCode == 429 || statusCode == 403 else { return }
        if statusCode == 403,
            let sso = Self.headerValue("X-GitHub-SSO", in: headers),
            sso.lowercased().contains("required")
        {
            return
        }
        let isZeroRemaining = Self.headerValue("X-RateLimit-Remaining", in: headers) == "0"
        let hasRetryAfter = Self.headerValue("Retry-After", in: headers) != nil
        guard statusCode == 429 || isZeroRemaining || hasRetryAfter else { return }
        let resource = Self.headerValue("X-RateLimit-Resource", in: headers) ?? "core"
        let resetAt = Self.parseRateLimitReset(headers: headers, now: now)
        await rateLimitTracker.recordRateLimited(
            resource: resource,
            resetAt: resetAt,
            isSecondary: statusCode == 429 || hasRetryAfter,
            now: now
        )
    }

    private func buildAuthenticatedRequest(
        method: String,
        url: URL,
        additionalHeaders: [String: String],
        body: Data?
    ) async throws -> HTTPRequest {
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
        return HTTPRequest(method: method, url: url, headers: headers, body: body)
    }

    private func emitTrace(
        method: String,
        operation: String,
        statusCode: Int?,
        elapsedMs: Int,
        errorSummary: String?,
        detail: String? = nil
    ) async {
        await traceHandler(
            APITraceEvent(
                timestamp: now(),
                method: method,
                operation: operation,
                statusCode: statusCode,
                wasNotModified: statusCode == 304,
                durationMilliseconds: max(elapsedMs, 0),
                errorSummary: errorSummary,
                detail: detail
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

    static func decodeRESTErrorBody(from data: Data) -> RESTErrorBodyDTO? {
        try? JSONDecoder().decode(RESTErrorBodyDTO.self, from: data)
    }

    private static func httpErrorSummary(for response: HTTPResponse) -> String {
        if let rawMessage = decodeRESTErrorBody(from: response.body)?.message {
            let trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return "HTTP \(response.statusCode): \(trimmed)"
            }
        }
        return "HTTP \(response.statusCode)"
    }

    static func throwIfHTTPFailure(_ response: HTTPResponse, path: String, now: Date) throws {
        guard response.statusCode >= 400 else { return }
        let decodedBody = decodeRESTErrorBody(from: response.body)
        let message = decodedBody?.message ?? "HTTP \(response.statusCode)"

        switch response.statusCode {
        case 401:
            throw GitHubAPIError.unauthorized(message: message)
        case 403:
            if let sso = headerValue("X-GitHub-SSO", in: response.headers),
                sso.lowercased().contains("required")
            {
                let parsed = parseSSOHeader(sso)
                throw GitHubAPIError.ssoRequired(
                    organization: parsed.organization,
                    authorizationURL: parsed.authorizationURL
                )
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
            throw GitHubAPIError.validationFailed(
                message: message,
                details: decodedBody?.formattedDetails ?? []
            )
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

    static func parseRetryAfterSeconds(headers: [String: String], now: Date) -> TimeInterval? {
        guard
            let raw = headerValue("Retry-After", in: headers)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else {
            return nil
        }
        if let seconds = Double(raw) {
            return max(seconds, 0)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: raw) {
            return max(date.timeIntervalSince(now), 0)
        }
        return nil
    }

    static func parseSSOHeader(_ header: String) -> (organization: String?, authorizationURL: URL?) {
        let url = parseSSOURL(from: header)
        return (parseSSOOrganization(from: url), url)
    }

    static func parseSSOOrganization(from url: URL?) -> String? {
        guard let url else { return nil }
        let components = url.pathComponents
        for (index, segment) in components.enumerated()
        where segment.caseInsensitiveCompare("orgs") == .orderedSame {
            let nextIndex = index + 1
            if nextIndex < components.count {
                let org = components[nextIndex].trimmingCharacters(in: .whitespacesAndNewlines)
                if !org.isEmpty && org != "/" {
                    return org
                }
            }
        }
        return nil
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

    static func parseRateLimitReset(headers: [String: String], now: Date) -> Date? {
        if let retryAfter = parseRetryAfterSeconds(headers: headers, now: now) {
            return now.addingTimeInterval(retryAfter)
        }
        if let resetEpoch = headerValue("X-RateLimit-Reset", in: headers).flatMap(Double.init) {
            return Date(timeIntervalSince1970: resetEpoch)
        }
        return nil
    }
}

struct RESTErrorItemDTO: Decodable {
    let resource: String?
    let field: String?
    let code: String?
    let message: String?

    var formattedDetail: String? {
        if let message, !message.isEmpty {
            return message
        }
        let parts = [resource, field, code].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ".")
    }
}

struct RESTErrorBodyDTO: Decodable {
    let message: String?
    let errors: [RESTErrorItemDTO]?

    var formattedDetails: [String] {
        (errors ?? []).compactMap(\.formattedDetail)
    }
}
