import Domain
import Foundation
import GitHubAPI
import TestSupport
import Testing

@Suite("GitHub Lazy Enrichment & Delegation Picker Tests")
struct GitHubEnrichmentTests {
    private func makeClient(
        transport: any HTTPTransport,
        now: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> GitHubSyncClient {
        let executor = GitHubRequestExecutor(
            transport: transport,
            tokenProvider: { "test-oauth-token" },
            sleep: { _ in },
            now: { now }
        )
        return GitHubSyncClient(executor: executor, now: { now })
    }

    private static func graphQLQuery(of request: HTTPRequest) -> String {
        let payload = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any]
        return payload?["query"] as? String ?? ""
    }

    private static func task(_ kind: TaskKind, _ number: Int, sources: Set<TaskSource>) -> TaskItem {
        TaskItem(
            canonicalID: TaskCanonicalID("\(kind == .pullRequest ? "pr" : "issue"):abraham/right-meow#\(number)"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: kind,
            number: number,
            title: "Task",
            url: URL(string: "https://github.com/abraham/right-meow/pull/\(number)")!,
            authorLogin: "abraham",
            sources: sources,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    @Test(
        "fetchFocusedTask loads a focused PR's branches, merge state, failing check runs, body, and comments in one request"
    )
    func focusedPullRequestInOneRequest() async throws {
        let json = """
            {
              "data": {
                "rateLimit": { "cost": 1, "remaining": 4999, "resetAt": "2026-12-06T15:00:00Z" },
                "repository": {
                  "pullRequest": {
                    "body": "Fixes pagination race.",
                    "headRefName": "fix/org-switch-race",
                    "baseRefName": "main",
                    "headRefOid": "abc123def456",
                    "mergeable": "CONFLICTING",
                    "mergeStateStatus": "DIRTY",
                    "author": { "login": "abraham", "__typename": "User", "avatarUrl": null },
                    "commits": { "nodes": [{ "commit": { "statusCheckRollup": { "contexts": { "nodes": [
                      { "__typename": "CheckRun", "name": "swift-test (macOS 26)", "status": "COMPLETED",
                        "conclusion": "FAILURE", "detailsUrl": null, "url": "https://github.com/abraham/right-meow/runs/1" },
                      { "__typename": "CheckRun", "name": "lint-check", "status": "COMPLETED", "conclusion": "TIMED_OUT",
                        "detailsUrl": "https://github.com/abraham/right-meow/runs/2", "url": null },
                      { "__typename": "CheckRun", "name": "build-archive", "status": "COMPLETED", "conclusion": "SUCCESS" },
                      { "__typename": "StatusContext" }
                    ] } } } }] },
                    "comments": { "nodes": [
                      { "databaseId": 11, "body": "Coverage report", "updatedAt": "2026-12-06T14:00:00Z",
                        "url": "https://github.com/abraham/right-meow/pull/418#issuecomment-11",
                        "author": { "login": "codecov", "__typename": "Bot", "avatarUrl": null } },
                      { "databaseId": 10, "body": "Cancel the prior Task before swap.", "updatedAt": "2026-12-06T14:05:00Z",
                        "url": "https://github.com/abraham/right-meow/pull/418#issuecomment-10",
                        "author": { "login": "octocat", "__typename": "User", "avatarUrl": null } }
                    ] },
                    "reviews": { "nodes": [] },
                    "timelineItems": { "nodes": [] }
                  }
                }
              }
            }
            """
        let transport = FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(json.utf8)))
        let client = makeClient(transport: transport)

        let enrichment = try await client.fetchFocusedTask(
            Self.task(.pullRequest, 418, sources: [.authoredPR]), currentUserLogin: "abraham", includeComments: true)

        let requests = await transport.requests
        #expect(requests.count == 1)
        let query = Self.graphQLQuery(of: try #require(requests.first))
        #expect(query.contains("query FocusedPullRequest"))
        #expect(query.contains("pullRequest(number: 418)"))
        let details = try #require(enrichment.pullRequest)
        #expect(details.headRefName == "fix/org-switch-race")
        #expect(details.baseRefName == "main")
        #expect(details.headSHA == "abc123def456")
        #expect(details.mergeableState == .known(.conflicting))
        #expect(details.body == "Fixes pagination race.")
        #expect(details.failingChecks.map(\.name) == ["swift-test (macOS 26)", "lint-check"])
        #expect(
            details.failingChecks.map(\.detailsURL?.absoluteString)
                == ["https://github.com/abraham/right-meow/runs/1", "https://github.com/abraham/right-meow/runs/2"])
        #expect(details.failingChecks.map(\.conclusion) == ["failure", "timed_out"])
        #expect(enrichment.recentComments.map(\.id) == [11, 10])
        // GraphQL drops the `[bot]` suffix; it's restored so logins match REST and github.com.
        #expect(enrichment.recentComments.map(\.authorLogin) == ["codecov[bot]", "octocat"])
        #expect(enrichment.recentComments.map(\.isAuthorBot) == [true, false])
        #expect(enrichment.actors.author?.login == "abraham")
    }

    @Test(
        "Focused merge state maps GraphQL mergeable/mergeStateStatus exactly like REST mergeable/mergeable_state",
        arguments: [
            ("MERGEABLE", "CLEAN", MergeableStateCase.clean),
            ("CONFLICTING", "UNKNOWN", .conflicting),
            ("MERGEABLE", "DIRTY", .conflicting),
            ("MERGEABLE", "BEHIND", .behind),
            ("MERGEABLE", "BLOCKED", .blocked),
            ("MERGEABLE", "UNSTABLE", .clean),
            ("MERGEABLE", "HAS_HOOKS", .clean),
            ("MERGEABLE", "UNKNOWN", .clean),
            ("UNKNOWN", "UNKNOWN", .computing),
        ] as [(String, String, MergeableStateCase)]
    )
    func focusedMergeStateMapping(mergeable: String, status: String, expected: MergeableStateCase) async throws {
        let json = """
            { "data": { "repository": { "pullRequest": {
              "mergeable": "\(mergeable)", "mergeStateStatus": "\(status)", "headRefOid": "sha"
            } } } }
            """
        let client = makeClient(
            transport: FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(json.utf8))))
        let enrichment = try await client.fetchFocusedTask(
            Self.task(.pullRequest, 1, sources: [.authoredPR]), currentUserLogin: "abraham", includeComments: false)
        #expect(enrichment.pullRequest?.mergeableState == expected.value)
    }

    @Test("fetchFocusedTask selects issue comments only when asked")
    func focusedIssueCommentsAreOptional() async throws {
        let json = """
            { "data": { "repository": { "issue": {
              "author": { "login": "sara", "__typename": "User", "avatarUrl": null }, "body": "Bug",
              "timelineItems": { "nodes": [] }
            } } } }
            """
        let transport = FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(json.utf8)))
        let client = makeClient(transport: transport)
        let issue = Self.task(.issue, 77, sources: [.assignedIssue])

        let enrichment = try await client.fetchFocusedTask(issue, currentUserLogin: "abraham", includeComments: false)
        _ = try await client.fetchFocusedTask(issue, currentUserLogin: "abraham", includeComments: true)

        #expect(enrichment.pullRequest == nil)
        #expect(enrichment.actors.body == "Bug")
        let queries = await transport.requests.map(Self.graphQLQuery(of:))
        #expect(queries.map { $0.contains("query FocusedIssue") } == [true, true])
        #expect(queries.map { $0.contains("comments(last: 10)") } == [false, true])
    }

    @Test("fetchRepoCopilotCapability detects copilot-swe-agent and parses .github/agents custom agent slugs")
    func repoCopilotCapabilityAndCustomAgents() async throws {
        let enabledJSON = """
            {
              "data": {
                "repository": {
                  "id": "R_123",
                  "defaultBranchRef": { "name": "main" },
                  "suggestedActors": {
                    "nodes": [
                      { "login": "copilot-swe-agent", "__typename": "Bot", "id": "BOT_COPILOT_42" },
                      { "login": "abraham", "__typename": "User" }
                    ]
                  },
                  "customAgentsTree": {
                    "entries": [
                      { "name": "performance-optimizer.agent.md" },
                      { "name": "security-reviewer.md" },
                      { "name": "README.txt" },
                      { "name": ".DS_Store" }
                    ]
                  }
                }
              }
            }
            """
        let disabledJSON = """
            {
              "data": {
                "repository": {
                  "id": "R_456",
                  "defaultBranchRef": { "name": "develop" },
                  "suggestedActors": { "nodes": [{ "login": "abraham", "__typename": "User" }] },
                  "customAgentsTree": null
                }
              }
            }
            """

        let transport = FakeHTTPTransport { request in
            let bodyText = String(decoding: request.body ?? Data(), as: UTF8.self)
            if bodyText.contains("payments") {
                return HTTPResponse(statusCode: 200, body: Data(enabledJSON.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(disabledJSON.utf8))
        }

        let client = makeClient(transport: transport)
        let enabled = try await client.fetchRepoCopilotCapability(owner: "acme-org", repo: "payments")
        #expect(enabled.repoFullName == "acme-org/payments")
        #expect(enabled.copilotAvailable == true)
        #expect(enabled.copilotBotGlobalID == "BOT_COPILOT_42")
        #expect(enabled.defaultBranch == "main")
        #expect(enabled.customAgents == ["performance-optimizer", "security-reviewer"])

        let disabled = try await client.fetchRepoCopilotCapability(owner: "acme-org", repo: "legacy")
        #expect(disabled.copilotAvailable == false)
        #expect(disabled.copilotBotGlobalID == nil)
        #expect(disabled.defaultBranch == "develop")
        #expect(disabled.customAgents.isEmpty)
    }

    @Test("fetchWorkspaceRepositories queries Personal vs Org endpoints conditionally with 1h TTL and handles 304")
    func workspaceRepositoriesConditional() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let reposJSON = """
            [
              {
                "name": "right-meow",
                "owner": { "login": "abraham" },
                "default_branch": "main",
                "private": false,
                "pushed_at": "2026-12-06T14:00:00Z"
              }
            ]
            """

        let transport = FakeHTTPTransport { request in
            if request.headers["If-None-Match"] == "\"repos-v1\"" {
                return HTTPResponse(statusCode: 304)
            }
            return HTTPResponse(statusCode: 200, headers: ["ETag": "\"repos-v1\""], body: Data(reposJSON.utf8))
        }
        let client = makeClient(transport: transport, now: now)

        let personalRes = try await client.fetchWorkspaceRepositories(
            scope: .personal(ownerLogin: "abraham"), validator: nil)
        guard case .modified(let repos, let validator) = personalRes else {
            Issue.record("Expected .modified")
            return
        }
        #expect(repos.count == 1)
        #expect(repos[0].fullName == "abraham/right-meow")
        #expect(validator?.pollIntervalSeconds == 3600)
        #expect(await transport.requests[0].url.absoluteString.contains("/user/repos"))
        #expect(await transport.requests[0].url.absoluteString.contains("affiliation=owner"))

        let cachedRes = try await client.fetchWorkspaceRepositories(
            scope: .personal(ownerLogin: "abraham"), validator: validator)
        if case .notModified = cachedRes {
            #expect(true)
        } else {
            Issue.record("Expected .notModified on 304")
        }

        _ = try await client.fetchWorkspaceRepositories(scope: .organization(login: "acme-org"), validator: nil)
        #expect(await transport.requests[2].url.absoluteString.contains("/orgs/acme-org/repos"))
    }

    @Test("fetchRepoBranches queries branches conditionally with 15m TTL and handles 304")
    func repoBranchesConditional() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let branchesJSON = #"[{"name":"main"},{"name":"release/v1"}]"#

        let transport = FakeHTTPTransport { request in
            if request.headers["If-None-Match"] == "\"br-1\"" {
                return HTTPResponse(statusCode: 304)
            }
            return HTTPResponse(statusCode: 200, headers: ["ETag": "\"br-1\""], body: Data(branchesJSON.utf8))
        }
        let client = makeClient(transport: transport, now: now)

        let first = try await client.fetchRepoBranches(owner: "acme-org", repo: "api", validator: nil)
        guard case .modified(let branches, let validator) = first else {
            Issue.record("Expected .modified")
            return
        }
        #expect(branches == ["main", "release/v1"])
        #expect(validator?.pollIntervalSeconds == 900)
        #expect(await transport.requests[0].url.absoluteString.contains("/repos/acme-org/api/branches"))

        let second = try await client.fetchRepoBranches(owner: "acme-org", repo: "api", validator: validator)
        if case .notModified = second {
            #expect(true)
        } else {
            Issue.record("Expected .notModified on 304")
        }
    }

    @Test(
        "Merge options list the repo's allowed methods, preselect the viewer default, and fall back when it's disallowed"
    )
    func pullRequestMergeOptions() async throws {
        func options(viewerDefault: String, merge: Bool, squash: Bool, rebase: Bool) async throws
            -> PullRequestMergeOptions
        {
            let json = """
                {
                  "data": {
                    "repository": {
                      "mergeCommitAllowed": \(merge),
                      "squashMergeAllowed": \(squash),
                      "rebaseMergeAllowed": \(rebase),
                      "viewerDefaultMergeMethod": "\(viewerDefault)",
                      "pullRequest": { "headRefOid": "abc123" }
                    }
                  }
                }
                """
            let transport = FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(json.utf8)))
            let client = makeClient(transport: transport)
            let result = try await client.fetchPullRequestMergeOptions(owner: "acme-org", repo: "payments", number: 418)
            let sent = String(decoding: try #require(await transport.requests.first?.body), as: UTF8.self)
            #expect(sent.contains("pullRequest(number: 418)"))
            return result
        }

        let squashDefault = try await options(viewerDefault: "SQUASH", merge: true, squash: true, rebase: false)
        #expect(
            squashDefault
                == PullRequestMergeOptions(
                    allowedMethods: [.merge, .squash], defaultMethod: .squash, headSHA: "abc123"))

        let disallowedDefault = try await options(viewerDefault: "MERGE", merge: false, squash: false, rebase: true)
        #expect(disallowedDefault.allowedMethods == [.rebase])
        #expect(disallowedDefault.defaultMethod == .rebase)
    }

    @Test("Pending workflows query extracts ACTION_REQUIRED workflow run IDs and ignores non-workflow suites")
    func pullRequestPendingWorkflows() async throws {
        let json = """
            {
              "data": {
                "repository": {
                  "pullRequest": {
                    "isCrossRepository": true,
                    "headRefOid": "sha-123",
                    "commits": {
                      "nodes": [
                        {
                          "commit": {
                            "checkSuites": {
                              "nodes": [
                                { "conclusion": "SUCCESS", "workflowRun": { "databaseId": 100 } },
                                { "conclusion": "ACTION_REQUIRED", "workflowRun": null },
                                { "conclusion": "ACTION_REQUIRED", "workflowRun": { "databaseId": 47914497680 } },
                                { "conclusion": "ACTION_REQUIRED", "workflowRun": { "databaseId": 47914497704 } }
                              ]
                            }
                          }
                        }
                      ]
                    }
                  }
                }
              }
            }
            """
        let transport = FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(json.utf8)))
        let client = makeClient(transport: transport)

        let pending = try await client.fetchPullRequestPendingWorkflows(owner: "acme-org", repo: "payments", number: 42)
        #expect(
            pending
                == PullRequestPendingWorkflows(
                    isCrossRepository: true,
                    headSHA: "sha-123",
                    runIDs: [47_914_497_680, 47_914_497_704]
                )
        )
    }

    @Test("fetchFocusedTask resolves PR author, review requester initiator, and Issue assigner")
    func focusedTaskActorsAndAvatarFetchSecurity() async throws {
        let prActorsJSON = """
            {
              "data": {
                "repository": {
                  "pullRequest": {
                    "author": {
                      "login": "alice",
                      "__typename": "User",
                      "avatarUrl": "https://avatars.githubusercontent.com/u/10?s=64"
                    },
                    "reviews": { "nodes": [] },
                    "timelineItems": {
                      "nodes": [
                        {
                          "__typename": "ReviewRequestedEvent",
                          "actor": {
                            "login": "carol",
                            "__typename": "User",
                            "avatarUrl": "https://avatars.githubusercontent.com/u/30?s=64"
                          },
                          "requestedReviewer": { "__typename": "User", "login": "someone-else" }
                        },
                        {
                          "__typename": "ReviewRequestedEvent",
                          "actor": {
                            "login": "bob",
                            "__typename": "User",
                            "avatarUrl": "https://avatars.githubusercontent.com/u/20?s=64"
                          },
                          "requestedReviewer": { "__typename": "User", "login": "abraham" }
                        }
                      ]
                    }
                  }
                }
              }
            }
            """
        let issueActorsJSON = """
            {
              "data": {
                "repository": {
                  "issue": {
                    "author": {
                      "login": "sara",
                      "__typename": "User",
                      "avatarUrl": "https://avatars.githubusercontent.com/u/40?s=64"
                    },
                    "body": "Fix webhook parsing",
                    "timelineItems": {
                      "nodes": [
                        {
                          "__typename": "AssignedEvent",
                          "actor": {
                            "login": "alex",
                            "__typename": "User",
                            "avatarUrl": "https://avatars.githubusercontent.com/u/50?s=64"
                          },
                          "assignee": { "__typename": "User", "login": "abraham" }
                        }
                      ]
                    }
                  }
                }
              }
            }
            """
        let avatarBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let transport = FakeHTTPTransport(responses: [
            HTTPResponse(statusCode: 200, body: Data(prActorsJSON.utf8)),
            HTTPResponse(statusCode: 200, body: Data(issueActorsJSON.utf8)),
            HTTPResponse(statusCode: 200, body: avatarBytes),
        ])
        let client = makeClient(transport: transport)

        let prTask = TaskItem(
            canonicalID: TaskCanonicalID("pr:acme-org/api#55"),
            repoOwner: "acme-org",
            repoName: "api",
            kind: .pullRequest,
            number: 55,
            title: "Review me",
            url: URL(string: "https://github.com/acme-org/api/pull/55")!,
            authorLogin: "alice",
            sources: [.reviewRequestedDirectly],
            updatedAt: Date()
        )
        let prActors = try await client.fetchFocusedTask(prTask, currentUserLogin: "abraham", includeComments: false)
            .actors
        #expect(
            prActors.author
                == TaskActor(login: "alice", avatarURL: URL(string: "https://avatars.githubusercontent.com/u/10?s=64")))
        #expect(
            prActors.initiator
                == TaskInitiator(
                    role: .reviewRequested,
                    actor: TaskActor(
                        login: "bob", avatarURL: URL(string: "https://avatars.githubusercontent.com/u/20?s=64"))
                )
        )

        let issueTask = TaskItem(
            canonicalID: TaskCanonicalID("issue:acme-org/api#77"),
            repoOwner: "acme-org",
            repoName: "api",
            kind: .issue,
            number: 77,
            title: "Webhook bug",
            url: URL(string: "https://github.com/acme-org/api/issues/77")!,
            authorLogin: "sara",
            sources: [.assignedIssue],
            updatedAt: Date()
        )
        let issueActors = try await client.fetchFocusedTask(
            issueTask, currentUserLogin: "abraham", includeComments: false
        ).actors
        #expect(issueActors.author?.login == "sara")
        #expect(issueActors.initiator?.role == .assigned)
        #expect(issueActors.initiator?.actor.login == "alex")
        #expect(issueActors.body == "Fix webhook parsing")

        // Avatar fetch sends NO Authorization header and rejects non-GitHub hosts.
        let fetched = try await client.fetchAvatarData(
            url: URL(string: "https://avatars.githubusercontent.com/u/20?s=64")!)
        #expect(fetched == avatarBytes)
        let avatarRequest = try #require(await transport.requests.last)
        #expect(avatarRequest.headers["Authorization"] == nil)

        await #expect(throws: GitHubAPIError.validationFailed(message: "Disallowed avatar host", details: [])) {
            _ = try await client.fetchAvatarData(url: URL(string: "https://evil.example.com/avatar.png")!)
        }
    }
}

/// `SignalAvailability<MergeableState>` cases as test arguments.
enum MergeableStateCase: Sendable, CustomTestStringConvertible {
    case clean, conflicting, behind, blocked, computing

    var value: SignalAvailability<MergeableState> {
        switch self {
        case .clean: .known(.clean)
        case .conflicting: .known(.conflicting)
        case .behind: .known(.behind)
        case .blocked: .known(.blocked)
        case .computing: .unknown(reason: "computing")
        }
    }

    var testDescription: String { "\(self)" }
}
