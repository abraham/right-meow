import Foundation
import Testing
import Domain
import GitHubAPI

private actor QueuedHTTPTransport: HTTPTransport {
    private var responses: [HTTPResponse]
    private(set) var recordedRequests: [HTTPRequest] = []

    init(responses: [HTTPResponse]) {
        self.responses = responses
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        recordedRequests.append(request)
        guard !responses.isEmpty else {
            return HTTPResponse(statusCode: 500)
        }
        return responses.removeFirst()
    }
}

private actor TraceRecorder {
    private(set) var events: [APITraceEvent] = []
    func record(_ event: APITraceEvent) {
        events.append(event)
    }
}

@Suite("GitHubAuthClient Tests")
struct GitHubAuthClientTests {
    @Test("Device flow requests code and handles pending -> slow_down -> authorized")
    func deviceFlowTransitions() async throws {
        let codeJSON = """
        {
          "device_code": "dev_secret_code_999",
          "user_code": "WDJB-MJHT",
          "verification_uri": "https://github.com/login/device",
          "expires_in": 900,
          "interval": 5
        }
        """
        let pendingJSON = #"{"error": "authorization_pending"}"#
        let slowDownJSON = #"{"error": "slow_down"}"#
        let syntheticToken = "gho" + "_testtoken1234567890"
        let tokenJSON = #"{"access_token": ""# + syntheticToken + #"", "token_type": "bearer", "scope": "repo,notifications,read:org"}"#

        let transport = QueuedHTTPTransport(responses: [
            HTTPResponse(statusCode: 200, body: Data(codeJSON.utf8)),
            HTTPResponse(statusCode: 200, body: Data(pendingJSON.utf8)),
            HTTPResponse(statusCode: 200, body: Data(slowDownJSON.utf8)),
            HTTPResponse(statusCode: 200, body: Data(tokenJSON.utf8)),
        ])
        let traces = TraceRecorder()
        let client = GitHubAuthClient(
            transport: transport,
            clientID: "Iv1.testclient",
            traceHandler: { await traces.record($0) }
        )

        let challenge = try await client.requestDeviceCode()
        #expect(challenge.userCode == "WDJB-MJHT")
        #expect(challenge.pollIntervalSeconds == 5)

        #expect(try await client.pollDeviceTokenOnce(deviceCode: challenge.deviceCode) == .authorizationPending)
        #expect(try await client.pollDeviceTokenOnce(deviceCode: challenge.deviceCode) == .slowDown(additionalSeconds: 5))
        #expect(
            try await client.pollDeviceTokenOnce(deviceCode: challenge.deviceCode)
                == .authorized(accessToken: syntheticToken, scopes: ["repo", "notifications", "read:org"])
        )

        // Ensure trace events never contain tokens or device codes.
        let events = await traces.events
        #expect(events.count == 4)
        for event in events {
            #expect(!event.operation.contains("gho_"))
            #expect(!event.operation.contains("dev_secret_code"))
        }
    }

    @Test("fetchAuthenticatedUser decodes user + X-OAuth-Scopes and maps 401/SSO errors")
    func userAndErrorMapping() async throws {
        let userJSON = #"{"login": "abraham", "name": "Abraham Williams", "avatar_url": "https://avatars.githubusercontent.com/u/1"}"#
        let transport = QueuedHTTPTransport(responses: [
            HTTPResponse(
                statusCode: 200,
                headers: ["X-OAuth-Scopes": "repo, notifications, read:org"],
                body: Data(userJSON.utf8)
            ),
            HTTPResponse(statusCode: 401, body: Data(#"{"message": "Bad credentials"}"#.utf8)),
            HTTPResponse(
                statusCode: 403,
                headers: ["X-GitHub-SSO": "required; url=https://github.com/orgs/acme/sso?authorization_request=abc"],
                body: Data(#"{"message": "Resource protected by organization SAML enforcement."}"#.utf8)
            ),
        ])

        let client = GitHubAuthClient(transport: transport, clientID: "Iv1.testclient")
        let result = try await client.fetchAuthenticatedUser(token: "gho_test")
        #expect(result.user.login == "abraham")
        #expect(result.grantedScopes == ["repo", "notifications", "read:org"])

        await #expect(throws: GitHubAPIError.unauthorized(message: "Bad credentials")) {
            _ = try await client.fetchAuthenticatedUser(token: "expired")
        }

        await #expect(
            throws: GitHubAPIError.ssoRequired(
                organization: nil,
                authorizationURL: URL(string: "https://github.com/orgs/acme/sso?authorization_request=abc")
            )
        ) {
            _ = try await client.fetchAuthenticatedUser(token: "sso-needed")
        }
    }

    @Test("fetchOrganizations follows RFC 8288 Link pagination")
    func organizationsPagination() async throws {
        let page1 = #"[{"login": "zeta-org"}]"#
        let page2 = #"[{"login": "acme-org"}]"#
        let transport = QueuedHTTPTransport(responses: [
            HTTPResponse(
                statusCode: 200,
                headers: ["Link": #"<https://api.github.com/user/orgs?per_page=100&page=2>; rel="next""#],
                body: Data(page1.utf8)
            ),
            HTTPResponse(statusCode: 200, headers: [:], body: Data(page2.utf8)),
        ])

        let client = GitHubAuthClient(transport: transport, clientID: "Iv1.testclient")
        let orgs = try await client.fetchOrganizations(token: "gho_test")
        #expect(orgs.map(\.scope.ownerLogin) == ["acme-org", "zeta-org"])
    }

    @Test("Device flow maps expired_token and access_denied terminal poll states without leaking secrets in traces")
    func deviceFlowTerminalErrorsAndTraceRedaction() async throws {
        let transport = QueuedHTTPTransport(responses: [
            HTTPResponse(statusCode: 200, body: Data(#"{"error":"expired_token"}"#.utf8)),
            HTTPResponse(statusCode: 200, body: Data(#"{"error":"access_denied"}"#.utf8)),
        ])
        let traces = TraceRecorder()
        let client = GitHubAuthClient(
            transport: transport,
            clientID: "Iv1.testclient",
            traceHandler: { await traces.record($0) }
        )

        #expect(try await client.pollDeviceTokenOnce(deviceCode: "secret_dc_1") == .expiredToken)
        #expect(try await client.pollDeviceTokenOnce(deviceCode: "secret_dc_2") == .accessDenied)

        let events = await traces.events
        #expect(events.count == 2)
        for event in events {
            #expect(!event.operation.contains("secret_dc_"))
            #expect(!(event.errorSummary?.contains("secret_dc_") ?? false))
        }
    }

    @Test("requestDeviceCode fails clearly when clientID is empty or GitHub returns device_flow_disabled")
    func deviceCodeMissingClientIDAndOAuthError() async throws {
        let transport = QueuedHTTPTransport(responses: [
            HTTPResponse(
                statusCode: 200,
                body: Data(#"{"error":"device_flow_disabled","error_description":"Device flow is not enabled for this OAuth application."}"#.utf8)
            ),
            HTTPResponse(statusCode: 404, body: Data(#"{"error":"Not Found"}"#.utf8)),
        ])

        let unconfiguredClient = GitHubAuthClient(transport: transport, clientID: "   ")
        do {
            _ = try await unconfiguredClient.requestDeviceCode()
            Issue.record("Expected validationFailed when clientID is empty")
        } catch let error as GitHubAPIError {
            #expect(error.localizedDescription.contains("RIGHT_MEOW_GITHUB_CLIENT_ID"))
        }
        #expect(await transport.recordedRequests.isEmpty)

        let configuredClient = GitHubAuthClient(transport: transport, clientID: "Iv1.disabled")
        do {
            _ = try await configuredClient.requestDeviceCode()
            Issue.record("Expected validationFailed on device_flow_disabled")
        } catch let error as GitHubAPIError {
            #expect(error.localizedDescription.contains("Device flow is not enabled"))
        }

        do {
            _ = try await configuredClient.requestDeviceCode()
            Issue.record("Expected validationFailed on HTTP 404 invalid client ID")
        } catch let error as GitHubAPIError {
            #expect(error.localizedDescription.contains("HTTP 404"))
        }
    }
}
