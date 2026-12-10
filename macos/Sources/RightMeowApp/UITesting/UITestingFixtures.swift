#if UITesting
    import Foundation
    import Domain
    import GitHubAPI
    import Storage
    import AppCore
    import AppComposition
    import TestSupport

    struct UITestingSeededContext: Sendable {
        let scenario: UITestingScenario
        let transport: FakeHTTPTransport
        let cacheStore: any GitHubCacheStore
        let validatorStore: any HTTPValidatorStore
        let blobStore: any ArtifactBlobStore
        let userStateStore: any UserStateStore
        let activityLogStore: any ActivityLogStore
        let tokenStore: any TokenStore
        let preferencesStore: any PreferencesStore
        let systemIO: RecordingSystemIO
        let fixedDate: Date

        func makeDependencies() -> AppDependencies {
            let fixedDate = fixedDate
            return AppDependencies(
                configuration: AppConfiguration(
                    oauthClientID: "uitesting-client",
                    isUITesting: true,
                    enableBackgroundPolling: false
                ),
                transport: transport,
                cacheStore: cacheStore,
                validatorStore: validatorStore,
                blobStore: blobStore,
                userStateStore: userStateStore,
                activityLogStore: activityLogStore,
                tokenStore: tokenStore,
                preferencesStore: preferencesStore,
                urlOpener: systemIO,
                clipboardCopier: systemIO,
                now: { fixedDate },
                requestRetrySleep: { _ in },
                coordinatorSleep: { _ in try await Task.sleep(for: .seconds(60)) }
            )
        }
    }

    enum UITestingFixtureSeeder {
        static let fixedTimestampString = "2026-12-06T12:00:00Z"
        static var fixedDate: Date {
            ISO8601DateFormatter().date(from: fixedTimestampString) ?? Date(timeIntervalSince1970: 1_796_558_400)
        }

        static func makeContext(for scenario: UITestingScenario) async throws -> UITestingSeededContext {
            assertNotMainThread()
            let cacheDB = try GitHubCacheDatabase(inMemory: true)
            let cacheStore: any GitHubCacheStore = cacheDB
            let validatorStore: any HTTPValidatorStore = cacheDB
            let userDB = try UserStateDatabase(inMemory: true, maxActivityEntries: 500)
            let userStateStore: any UserStateStore = userDB
            let activityLogStore: any ActivityLogStore = userDB

            let blobStore = InMemoryArtifactBlobStore()
            let tokenStore = InMemoryTokenStore()
            let preferencesStore = UserDefaultsPreferencesStore(
                suiteName: "com.abraham.right-meow.uitesting.\(scenario.rawValue).\(UUID().uuidString)"
            )
            await preferencesStore.resetToDefaults()

            if scenario.startsSignedIn {
                let syntheticToken = "ui" + "test_session_\(scenario.rawValue)"
                try? await tokenStore.saveSession(
                    AuthSession(
                        accessToken: syntheticToken,
                        user: AuthenticatedUser(login: "abraham", displayName: "Abraham"),
                        scopes: ["repo", "notifications", "read:org"],
                        createdAt: fixedDate
                    )
                )
            }

            if scenario == .copilotAvailable || scenario == .copilotUnavailable {
                _ = await preferencesStore.update {
                    $0.lastWorkspaceScope = .organization(login: "acme-org")
                }
            }

            if scenario == .activityLog {
                await activityLogStore.append(
                    ActivityEntry(
                        timestamp: fixedDate.addingTimeInterval(-30),
                        category: .api,
                        summary: "GET /notifications returned 403 rate limit",
                        endpointOrAction: "GET /notifications",
                        httpStatus: 403,
                        durationMilliseconds: 42,
                        outcome: .warning,
                        redactedDetails: "Retry after 2026-12-06T12:34:00Z"
                    )
                )
            }

            // Fails immediately on any request a scenario hasn't scripted.
            let transport = FakeHTTPTransport(handler: makeTransportHandler(for: scenario))

            return UITestingSeededContext(
                scenario: scenario,
                transport: transport,
                cacheStore: cacheStore,
                validatorStore: validatorStore,
                blobStore: blobStore,
                userStateStore: userStateStore,
                activityLogStore: activityLogStore,
                tokenStore: tokenStore,
                preferencesStore: preferencesStore,
                systemIO: RecordingSystemIO(),
                fixedDate: fixedDate
            )
        }

        // MARK: - Scripted HTTP Responses

        private static func makeTransportHandler(for scenario: UITestingScenario) -> FakeHTTPTransport.Handler {
            return { request in
                let url = request.url.absoluteString
                let path = request.url.path
                let method = request.method.uppercased()
                let bodyText = request.body.flatMap { String(data: $0, encoding: .utf8) } ?? ""

                // OAuth Device Flow endpoints
                if path == "/login/device/code" {
                    return jsonResponse(
                        statusCode: 200,
                        json: """
                            {
                              "device_code": "dc-ui-smoke-1",
                              "user_code": "WDJB-MJHT",
                              "verification_uri": "https://github.com/login/device",
                              "expires_in": 900,
                              "interval": 60
                            }
                            """
                    )
                }
                if path == "/login/oauth/access_token" {
                    return jsonResponse(statusCode: 200, json: #"{"error":"authorization_pending"}"#)
                }

                // Authenticated user & organizations
                if path == "/user" && method == "GET" {
                    return jsonResponse(
                        statusCode: 200,
                        json: #"{"id":42,"login":"abraham","name":"Abraham"}"#,
                        headers: ["X-OAuth-Scopes": "repo, notifications, read:org"]
                    )
                }
                if path == "/user/orgs" && method == "GET" {
                    return jsonResponse(
                        statusCode: 200,
                        json: #"[{"id":9001,"login":"acme-org"}]"#
                    )
                }

                // Notifications endpoint
                if path == "/notifications" && method == "GET" {
                    if scenario == .activityLog {
                        return jsonResponse(
                            statusCode: 403,
                            json: #"{"message":"API rate limit exceeded"}"#,
                            headers: [
                                "X-RateLimit-Remaining": "0",
                                "X-RateLimit-Reset": "1796560440",
                            ]
                        )
                    }
                    return jsonResponse(statusCode: 200, json: "[]", headers: ["X-Poll-Interval": "60"])
                }

                // Copilot cloud agent tasks endpoint
                if path == "/agents/tasks" && method == "GET" {
                    if scenario == .authenticatedFocus {
                        return jsonResponse(
                            statusCode: 200,
                            json: """
                                {
                                  "tasks": [
                                    {
                                      "id": "task-420",
                                      "name": "Polish Focus Card keyboard shortcuts",
                                      "state": "waiting_for_user",
                                      "html_url": "https://github.com/abraham/right-meow/copilot/tasks/task-420",
                                      "artifacts": [{"provider": "github", "type": "pull", "data": {"id": 420}}],
                                      "updated_at": "2026-12-06T11:55:00Z"
                                    }
                                  ]
                                }
                                """
                        )
                    }
                    return jsonResponse(statusCode: 200, json: #"{"tasks":[]}"#)
                }

                // Copilot repo & branch discovery endpoints
                if path.hasSuffix("/branches") && method == "GET" {
                    return jsonResponse(statusCode: 200, json: #"[{"name":"main"},{"name":"develop"}]"#)
                }
                if path == "/user/repos" && method == "GET" {
                    return jsonResponse(
                        statusCode: 200,
                        json:
                            #"[{"name":"right-meow","owner":{"login":"abraham"},"default_branch":"main","private":false,"archived":false}]"#
                    )
                }
                if path.hasPrefix("/orgs/") && path.hasSuffix("/repos") && method == "GET" {
                    return jsonResponse(
                        statusCode: 200,
                        json:
                            #"[{"name":"payments","owner":{"login":"acme-org"},"default_branch":"main","private":true,"archived":false},{"name":"api","owner":{"login":"acme-org"},"default_branch":"main","private":true,"archived":false}]"#
                    )
                }

                // PR Review submission (Scenario 5: mocked HTTP 422 draft preservation)
                if path.hasSuffix("/reviews") && method == "POST" {
                    if scenario == .reviewErrorDraft {
                        return jsonResponse(
                            statusCode: 422,
                            json: #"{"message":"Pull request is already closed"}"#
                        )
                    }
                    return jsonResponse(statusCode: 200, json: #"{"id":1,"state":"APPROVED"}"#)
                }

                // Issue Copilot assignment
                if path.hasSuffix("/assignees") && method == "POST" {
                    return jsonResponse(statusCode: 201, json: #"{"id":884}"#)
                }

                // GraphQL queries
                if path == "/graphql" && method == "POST" {
                    if bodyText.contains("suggestedActors") {
                        let copilotAvailable = (scenario != .copilotUnavailable)
                        let actors =
                            copilotAvailable
                            ? #"{"login":"copilot-swe-agent","__typename":"Bot","id":"BOT_COPILOT"}"#
                            : #"{"login":"abraham","__typename":"User"}"#
                        let agents = copilotAvailable ? #"{"name":"test-writer.agent.md"}"# : ""
                        return jsonResponse(
                            statusCode: 200,
                            json: """
                                {
                                  "data": {
                                    "repository": {
                                      "id": "R_1",
                                      "defaultBranchRef": { "name": "main" },
                                      "suggestedActors": { "nodes": [\(actors)] },
                                      "customAgentsTree": { "entries": [\(agents)] }
                                    }
                                  }
                                }
                                """
                        )
                    }

                    // Focused PR card (one query): clean, no failing checks or comments.
                    if bodyText.contains("query FocusedPullRequest") {
                        return jsonResponse(
                            statusCode: 200,
                            json: """
                                {
                                  "data": {
                                    "repository": {
                                      "pullRequest": {
                                        "body": "Resolves org switch race condition.",
                                        "headRefName": "feat/fix-race",
                                        "baseRefName": "main",
                                        "headRefOid": "abc1234",
                                        "mergeable": "MERGEABLE",
                                        "mergeStateStatus": "CLEAN",
                                        "commits": { "nodes": [] },
                                        "comments": { "nodes": [] }
                                      }
                                    }
                                  }
                                }
                                """
                        )
                    }

                    if bodyText.contains("pullRequest(number:") {
                        return jsonResponse(
                            statusCode: 200,
                            json: """
                                {
                                  "data": {
                                    "repository": {
                                      "pullRequest": {
                                        "headRefName": "feat/fix-race",
                                        "baseRefName": "main",
                                        "headRefOid": "abc1234",
                                        "body": "Resolves org switch race condition."
                                      }
                                    }
                                  }
                                }
                                """
                        )
                    }

                    // Hydration and merge-state lookups carry node IDs but no scope, so search both payloads.
                    if bodyText.contains("nodes(ids:") {
                        return jsonResponse(statusCode: 200, json: nodesPayload(for: scenario, bodyText: bodyText))
                    }

                    // Workspace discovery (and legacy work) searches
                    let isOrgQuery = bodyText.contains("org:acme-org")
                    return jsonResponse(
                        statusCode: 200,
                        json: workspaceGraphQLPayload(for: scenario, isOrgQuery: isOrgQuery)
                    )
                }

                throw GitHubAPIError.network(
                    code: -1,
                    message: "Unexpected unscripted --uitesting request: \(method) \(url)"
                )
            }
        }

        private static func nodesPayload(for scenario: UITestingScenario, bodyText: String) -> String {
            let payload = (try? JSONSerialization.jsonObject(with: Data(bodyText.utf8))) as? [String: Any]
            let query = payload?["query"] as? String ?? ""
            var requested: Set<String> = []
            if let open = query.range(of: "nodes(ids: ["),
                let close = query.range(of: "]", range: open.upperBound..<query.endIndex)
            {
                requested = Set(
                    query[open.upperBound..<close.lowerBound].split(separator: ",")
                        .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) })
            }
            var nodes: [Any] = []
            for isOrgQuery in [false, true] {
                let json = workspaceGraphQLPayload(for: scenario, isOrgQuery: isOrgQuery)
                let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
                let searches = (object?["data"] as? [String: Any])?.values.compactMap { $0 as? [String: Any] } ?? []
                for search in searches {
                    for case let node as [String: Any] in search["nodes"] as? [Any] ?? [] {
                        if let id = node["id"] as? String, requested.remove(id) != nil {
                            nodes.append(node)
                        }
                    }
                }
            }
            let data = (try? JSONSerialization.data(withJSONObject: ["data": ["nodes": nodes]])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }

        private static func workspaceGraphQLPayload(for scenario: UITestingScenario, isOrgQuery: Bool) -> String {
            switch scenario {
            case .onboarding, .storageUnavailable:
                return graphQLEnvelope()

            case .authenticatedFocus:
                if isOrgQuery {
                    return graphQLEnvelope()
                }
                return graphQLEnvelope(
                    authoredPRs: [
                        prNode(
                            owner: "abraham", repo: "right-meow", number: 420,
                            title: "Polish Focus Card keyboard shortcuts"),
                        prNode(
                            owner: "abraham",
                            repo: "right-meow",
                            number: 418,
                            title: "Fix org switch race",
                            mergeable: "CONFLICTING",
                            mergeStateStatus: "DIRTY"
                        ),
                    ],
                    assignedIssues: [
                        issueNode(owner: "abraham", repo: "right-meow", number: 101, title: "Update README")
                    ]
                )

            case .activityLog:
                if isOrgQuery {
                    return graphQLEnvelope()
                }
                // `/notifications` exhausts the shared REST `core` rate-limit pool in this scenario, so PR #420 must
                // rank #1 from the healthy GraphQL pool alone without racing `/agents/tasks`.
                return graphQLEnvelope(
                    authoredPRs: [
                        prNode(
                            owner: "abraham",
                            repo: "right-meow",
                            number: 420,
                            title: "Polish Focus Card keyboard shortcuts",
                            mergeable: "CONFLICTING",
                            mergeStateStatus: "DIRTY"
                        )
                    ],
                    assignedIssues: [
                        issueNode(owner: "abraham", repo: "right-meow", number: 101, title: "Update README")
                    ]
                )

            case .workspaceSwitch:
                if isOrgQuery {
                    return graphQLEnvelope(
                        reviewRequestedPRs: [
                            prNode(
                                owner: "acme-org",
                                repo: "api",
                                number: 700,
                                title: "Harden webhook signature verification",
                                author: "sara",
                                directReviewer: "abraham"
                            )
                        ]
                    )
                }
                return graphQLEnvelope(
                    assignedIssues: [
                        issueNode(
                            owner: "abraham", repo: "right-meow", number: 12, title: "Refine workspace badge count")
                    ]
                )

            case .reviewErrorDraft:
                return graphQLEnvelope(
                    authoredPRs: [
                        prNode(
                            owner: "abraham",
                            repo: "right-meow",
                            number: 418,
                            title: "Fix org switch race",
                            mergeable: "CONFLICTING",
                            mergeStateStatus: "DIRTY"
                        )
                    ]
                )

            case .snoozeToEmpty:
                return graphQLEnvelope(
                    assignedIssues: [
                        issueNode(owner: "abraham", repo: "right-meow", number: 101, title: "Update README")
                    ]
                )

            case .copilotAvailable, .copilotUnavailable:
                if isOrgQuery {
                    return graphQLEnvelope(
                        assignedIssues: [
                            issueNode(
                                owner: "acme-org", repo: "payments", number: 884, title: "Add 0-byte payload validation"
                            )
                        ]
                    )
                }
                return graphQLEnvelope()

            case .rapidTriage:
                return graphQLEnvelope(
                    assignedIssues: [
                        issueNode(owner: "abraham", repo: "right-meow", number: 201, title: "Task Alpha"),
                        issueNode(owner: "abraham", repo: "right-meow", number: 202, title: "Task Beta"),
                        issueNode(owner: "abraham", repo: "right-meow", number: 203, title: "Task Gamma"),
                        issueNode(owner: "abraham", repo: "right-meow", number: 204, title: "Task Delta"),
                        issueNode(owner: "abraham", repo: "right-meow", number: 205, title: "Task Epsilon"),
                    ]
                )
            }
        }

        private static func prNode(
            owner: String,
            repo: String,
            number: Int,
            title: String,
            author: String = "abraham",
            mergeable: String = "MERGEABLE",
            mergeStateStatus: String = "CLEAN",
            directReviewer: String? = nil
        ) -> String {
            let reviewer =
                directReviewer.map {
                    #"{"requestedReviewer":{"__typename":"User","login":""# + $0 + #""}}"#
                } ?? ""
            return """
                {
                  "__typename": "PullRequest",
                  "id": "PR_\(owner)_\(repo)_\(number)",
                  "number": \(number),
                  "title": "\(title)",
                  "url": "https://github.com/\(owner)/\(repo)/pull/\(number)",
                  "state": "OPEN",
                  "isDraft": false,
                  "updatedAt": "2026-12-06T11:50:00Z",
                  "additions": 120,
                  "deletions": 24,
                  "repository": { "name": "\(repo)", "owner": { "login": "\(owner)" } },
                  "author": { "login": "\(author)", "__typename": "User" },
                  "mergeable": "\(mergeable)",
                  "mergeStateStatus": "\(mergeStateStatus)",
                  "reviewDecision": null,
                  "reviewRequests": { "nodes": [\(reviewer)] },
                  "commits": {
                    "nodes": [
                      {
                        "commit": {
                          "statusCheckRollup": { "state": "SUCCESS" }
                        }
                      }
                    ]
                  },
                  "reviewThreads": { "nodes": [] },
                  "comments": { "nodes": [] }
                }
                """
        }

        private static func issueNode(
            owner: String,
            repo: String,
            number: Int,
            title: String
        ) -> String {
            """
            {
              "__typename": "Issue",
              "id": "I_\(owner)_\(repo)_\(number)",
              "number": \(number),
              "title": "\(title)",
              "url": "https://github.com/\(owner)/\(repo)/issues/\(number)",
              "state": "OPEN",
              "updatedAt": "2026-12-06T11:50:00Z",
              "repository": { "name": "\(repo)", "owner": { "login": "\(owner)" } },
              "author": { "login": "sara", "__typename": "User" },
              "comments": { "nodes": [] }
            }
            """
        }

        private static func graphQLEnvelope(
            authoredPRs: [String] = [],
            assignedPRs: [String] = [],
            reviewRequestedPRs: [String] = [],
            assignedIssues: [String] = [],
            mentionedItems: [String] = []
        ) -> String {
            """
            {
              "data": {
                "rateLimit": { "cost": 2, "remaining": 4998, "resetAt": "2026-12-06T13:00:00Z" },
                "authoredPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [\(authoredPRs.joined(separator: ","))] },
                "assignedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [\(assignedPRs.joined(separator: ","))] },
                "reviewRequestedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [\(reviewRequestedPRs.joined(separator: ","))] },
                "assignedIssues": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [\(assignedIssues.joined(separator: ","))] },
                "mentionedItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [\(mentionedItems.joined(separator: ","))] }
              }
            }
            """
        }

        private static func jsonResponse(
            statusCode: Int,
            json: String,
            headers: [String: String] = [:]
        ) -> HTTPResponse {
            var allHeaders = ["Content-Type": "application/json"]
            for (key, value) in headers {
                allHeaders[key] = value
            }
            return HTTPResponse(statusCode: statusCode, headers: allHeaders, body: Data(json.utf8))
        }
    }
#endif
