package import Domain
package import Foundation

/// Implements GitHub OAuth Device Flow (`github.com`) and user/org discovery (`api.github.com`).
package actor GitHubAuthClient: GitHubAuthProviding {
    package static let defaultRequestedScopes = ["repo", "notifications", "read:org", "read:project"]

    /// Whether a token can read Projects (v2) fields; `project` (read/write) implies `read:project`.
    package static func canReadProjects(grantedScopes: [String]) -> Bool {
        grantedScopes.contains("read:project") || grantedScopes.contains("project")
    }

    private let transport: any HTTPTransport
    private let clientID: String
    private let appVersion: String
    private let webBaseURL: URL
    private let apiBaseURL: URL
    private let traceHandler: @Sendable (APITraceEvent) async -> Void
    private let maxOrgPages: Int

    package init(
        transport: any HTTPTransport,
        clientID: String,
        appVersion: String = "0.1.0",
        webBaseURL: URL = URL(string: "https://github.com")!,
        apiBaseURL: URL = URL(string: "https://api.github.com")!,
        maxOrgPages: Int = 5,
        traceHandler: @escaping @Sendable (APITraceEvent) async -> Void = { _ in }
    ) {
        self.transport = transport
        self.clientID = clientID
        self.appVersion = appVersion
        self.webBaseURL = webBaseURL
        self.apiBaseURL = apiBaseURL
        self.maxOrgPages = maxOrgPages
        self.traceHandler = traceHandler
    }

    package func requestDeviceCode(scopes: [String] = GitHubAuthClient.defaultRequestedScopes) async throws
        -> DeviceCodeChallenge
    {
        assertNotMainThread()
        let trimmedClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty else {
            throw GitHubAPIError.validationFailed(
                message:
                    "GitHub OAuth Client ID is not configured. Set RIGHT_MEOW_GITHUB_CLIENT_ID (or RightMeowGitHubClientID in Info.plist) to a GitHub App or OAuth App Client ID with Device Flow enabled.",
                details: []
            )
        }

        let url = webBaseURL.appendingPathComponent("login/device/code")
        let body = Self.formEncoded([
            ("client_id", trimmedClientID),
            ("scope", scopes.joined(separator: " ")),
        ])
        let request = HTTPRequest(
            method: "POST",
            url: url,
            headers: [
                "Accept": "application/json",
                "Content-Type": "application/x-www-form-urlencoded",
                "User-Agent": "RightMeow/\(appVersion) (macOS)",
            ],
            body: body
        )

        let response = try await executeWithTrace(request, operation: "POST /login/device/code")
        if response.statusCode == 404 {
            throw GitHubAPIError.validationFailed(
                message:
                    "GitHub rejected the OAuth Client ID (HTTP 404). Verify RIGHT_MEOW_GITHUB_CLIENT_ID and ensure Device Flow is enabled on your GitHub OAuth App or GitHub App.",
                details: []
            )
        }
        try Self.throwIfHTTPFailure(response, path: "/login/device/code")

        if let oauthError = try? JSONDecoder().decode(OAuthErrorBodyDTO.self, from: response.body),
            let code = oauthError.error, !code.isEmpty
        {
            let detail = oauthError.errorDescription ?? code
            throw GitHubAPIError.validationFailed(
                message: "GitHub Device Flow error (\(code)): \(detail)",
                details: []
            )
        }

        let dto: DeviceCodeResponseDTO
        do {
            dto = try JSONDecoder().decode(DeviceCodeResponseDTO.self, from: response.body)
        } catch {
            throw GitHubAPIError.decoding(endpoint: "/login/device/code", message: error.localizedDescription)
        }
        guard let verificationURL = URL(string: dto.verificationURI) else {
            throw GitHubAPIError.decoding(endpoint: "/login/device/code", message: "Invalid verification_uri")
        }
        return DeviceCodeChallenge(
            deviceCode: dto.deviceCode,
            userCode: dto.userCode,
            verificationURI: verificationURL,
            expiresAt: Date().addingTimeInterval(TimeInterval(dto.expiresIn)),
            pollIntervalSeconds: TimeInterval(max(dto.interval, 1))
        )
    }

    package func pollDeviceTokenOnce(deviceCode: String) async throws -> DeviceTokenPollResult {
        assertNotMainThread()
        let url = webBaseURL.appendingPathComponent("login/oauth/access_token")
        let body = Self.formEncoded([
            ("client_id", clientID),
            ("device_code", deviceCode),
            ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
        ])
        let request = HTTPRequest(
            method: "POST",
            url: url,
            headers: [
                "Accept": "application/json",
                "Content-Type": "application/x-www-form-urlencoded",
                "User-Agent": "RightMeow/\(appVersion) (macOS)",
            ],
            body: body
        )

        let response = try await executeWithTrace(request, operation: "POST /login/oauth/access_token")
        try Self.throwIfHTTPFailure(response, path: "/login/oauth/access_token")

        let dto: AccessTokenResponseDTO
        do {
            dto = try JSONDecoder().decode(AccessTokenResponseDTO.self, from: response.body)
        } catch {
            throw GitHubAPIError.decoding(endpoint: "/login/oauth/access_token", message: error.localizedDescription)
        }

        if let token = dto.accessToken, !token.isEmpty {
            let scopes = (dto.scope ?? "")
                .split { $0 == "," || $0 == " " }
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return .authorized(accessToken: token, scopes: scopes)
        }

        switch dto.error {
        case "authorization_pending":
            return .authorizationPending
        case "slow_down":
            return .slowDown(additionalSeconds: 5)
        case "expired_token":
            return .expiredToken
        case "access_denied":
            return .accessDenied
        case let other?:
            throw GitHubAPIError.forbidden(message: dto.errorDescription ?? other, missingScope: nil)
        case nil:
            throw GitHubAPIError.decoding(
                endpoint: "/login/oauth/access_token", message: "Missing access_token and error")
        }
    }

    package func fetchAuthenticatedUser(token: String) async throws -> AuthenticatedUserResult {
        assertNotMainThread()
        let url = apiBaseURL.appendingPathComponent("user")
        let request = HTTPRequest(
            method: "GET",
            url: url,
            headers: apiHeaders(token: token)
        )
        let response = try await executeWithTrace(request, operation: "GET /user")
        try Self.throwIfHTTPFailure(response, path: "/user")

        let dto: UserDTO
        do {
            dto = try JSONDecoder().decode(UserDTO.self, from: response.body)
        } catch {
            throw GitHubAPIError.decoding(endpoint: "/user", message: error.localizedDescription)
        }

        let scopeHeader = Self.headerValue("X-OAuth-Scopes", in: response.headers) ?? ""
        let scopes =
            scopeHeader
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        return AuthenticatedUserResult(
            user: AuthenticatedUser(
                login: dto.login,
                displayName: dto.name,
                avatarURL: dto.avatarURL.flatMap(URL.init(string:))
            ),
            grantedScopes: scopes
        )
    }

    package func fetchOrganizations(token: String) async throws -> [WorkspaceSummary] {
        assertNotMainThread()
        var components = URLComponents(
            url: apiBaseURL.appendingPathComponent("user/orgs"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "per_page", value: "100")]
        var nextURL = components.url

        var summaries: [WorkspaceSummary] = []
        var pagesFetched = 0

        while let url = nextURL, pagesFetched < maxOrgPages {
            let request = HTTPRequest(method: "GET", url: url, headers: apiHeaders(token: token))
            let response = try await executeWithTrace(request, operation: "GET /user/orgs")
            try Self.throwIfHTTPFailure(response, path: "/user/orgs")

            let dtos: [OrgDTO]
            do {
                dtos = try JSONDecoder().decode([OrgDTO].self, from: response.body)
            } catch {
                throw GitHubAPIError.decoding(endpoint: "/user/orgs", message: error.localizedDescription)
            }
            summaries.append(
                contentsOf: dtos.map { org in
                    WorkspaceSummary(
                        scope: .organization(login: org.login),
                        displayName: org.login,
                        queuedCount: 0,
                        ssoStatus: .ok
                    )
                })
            pagesFetched += 1
            nextURL = LinkPagination.nextURL(from: Self.headerValue("Link", in: response.headers))
        }

        return summaries.sorted {
            $0.scope.ownerLogin.localizedCaseInsensitiveCompare($1.scope.ownerLogin) == .orderedAscending
        }
    }

    // MARK: - Helpers

    private func apiHeaders(token: String) -> [String: String] {
        [
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "Authorization": "Bearer \(token)",
            "User-Agent": "RightMeow/\(appVersion) (macOS)",
        ]
    }

    private func executeWithTrace(_ request: HTTPRequest, operation: String) async throws -> HTTPResponse {
        let start = ContinuousClock.now
        do {
            let response = try await transport.send(request)
            let elapsedMs =
                Int(start.duration(to: .now).components.seconds * 1000)
                + Int(start.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)
            let errorSummary = response.statusCode >= 400 ? "HTTP \(response.statusCode)" : nil
            await traceHandler(
                APITraceEvent(
                    method: request.method,
                    operation: operation,
                    statusCode: response.statusCode,
                    wasNotModified: response.statusCode == 304,
                    durationMilliseconds: max(elapsedMs, 0),
                    errorSummary: errorSummary
                )
            )
            return response
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let elapsedMs = Int(start.duration(to: .now).components.seconds * 1000)
            await traceHandler(
                APITraceEvent(
                    method: request.method,
                    operation: operation,
                    statusCode: nil,
                    wasNotModified: false,
                    durationMilliseconds: max(elapsedMs, 0),
                    errorSummary: error.localizedDescription
                )
            )
            throw GitHubAPIError.network(code: -1, message: error.localizedDescription)
        }
    }

    private static func throwIfHTTPFailure(_ response: HTTPResponse, path: String) throws {
        guard response.statusCode >= 400 else { return }
        let errorDTO = try? JSONDecoder().decode(ErrorBodyDTO.self, from: response.body)
        let message =
            errorDTO?.message ?? errorDTO?.errorDescription ?? errorDTO?.error ?? "HTTP \(response.statusCode)"

        switch response.statusCode {
        case 401:
            throw GitHubAPIError.unauthorized(message: message)
        case 403:
            if let ssoHeader = headerValue("X-GitHub-SSO", in: response.headers),
                ssoHeader.lowercased().contains("required")
            {
                throw GitHubAPIError.ssoRequired(organization: nil, authorizationURL: parseSSOURL(from: ssoHeader))
            }
            if headerValue("X-RateLimit-Remaining", in: response.headers) == "0"
                || headerValue("Retry-After", in: response.headers) != nil
            {
                throw GitHubAPIError.rateLimited(
                    resource: headerValue("X-RateLimit-Resource", in: response.headers) ?? "core",
                    resetAt: parseRateLimitReset(headers: response.headers),
                    isSecondary: headerValue("Retry-After", in: response.headers) != nil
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
                resetAt: parseRateLimitReset(headers: response.headers),
                isSecondary: true
            )
        default:
            throw GitHubAPIError.serverError(statusCode: response.statusCode, message: message)
        }
    }

    private static func headerValue(_ name: String, in headers: [String: String]) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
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

    private static func parseRateLimitReset(headers: [String: String]) -> Date? {
        if let retryAfter = headerValue("Retry-After", in: headers), let secs = Double(retryAfter) {
            return Date().addingTimeInterval(secs)
        }
        if let reset = headerValue("X-RateLimit-Reset", in: headers), let epoch = Double(reset) {
            return Date(timeIntervalSince1970: epoch)
        }
        return nil
    }

    private static func formEncoded(_ pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        let body = pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(body.utf8)
    }
}

private struct DeviceCodeResponseDTO: Decodable {
    let deviceCode: String
    let userCode: String
    let verificationURI: String
    let expiresIn: Int
    let interval: Int

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case expiresIn = "expires_in"
        case interval
    }
}

private struct AccessTokenResponseDTO: Decodable {
    let accessToken: String?
    let scope: String?
    let error: String?
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case scope
        case error
        case errorDescription = "error_description"
    }
}

private struct UserDTO: Decodable {
    let login: String
    let name: String?
    let avatarURL: String?

    enum CodingKeys: String, CodingKey {
        case login
        case name
        case avatarURL = "avatar_url"
    }
}

private struct OrgDTO: Decodable {
    let login: String
}

private struct OAuthErrorBodyDTO: Decodable {
    let error: String?
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
    }
}

private struct ErrorBodyDTO: Decodable {
    let message: String?
    let error: String?
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case message
        case error
        case errorDescription = "error_description"
    }
}
