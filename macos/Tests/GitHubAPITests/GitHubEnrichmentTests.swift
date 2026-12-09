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

    @Test(
        "fetchFocusedPRDetails resolves headSHA via PR endpoint, filters failing check-runs, and decodes comments with bot flags"
    )
    func focusedPRDetailsWithoutHeadSHA() async throws {
        let prJSON = """
            {
              "body": "Fixes pagination race.",
              "mergeable": false,
              "mergeable_state": "dirty",
              "head": { "ref": "fix/org-switch-race", "sha": "abc123def456" },
              "base": { "ref": "main", "sha": "999888777" }
            }
            """
        let checksJSON = """
            {
              "check_runs": [
                { "name": "swift-test (macOS 26)", "status": "completed", "conclusion": "failure", "html_url": "https://github.com/abraham/right-meow/runs/1" },
                { "name": "lint-check", "status": "completed", "conclusion": "timed_out", "details_url": "https://github.com/abraham/right-meow/runs/2" },
                { "name": "build-archive", "status": "completed", "conclusion": "success" }
              ]
            }
            """
        let commentsJSON = """
            [
              {
                "id": 10,
                "user": { "login": "octocat", "type": "User" },
                "body": "Cancel the prior Task before swap.",
                "updated_at": "2026-12-06T14:05:00Z",
                "html_url": "https://github.com/abraham/right-meow/pull/418#issuecomment-10"
              },
              {
                "id": 11,
                "user": { "login": "codecov[bot]", "type": "Bot" },
                "body": "Coverage report",
                "updated_at": "2026-12-06T14:00:00Z"
              }
            ]
            """

        let transport = FakeHTTPTransport { request in
            let path = request.url.path
            if path.hasSuffix("/pulls/418") {
                return HTTPResponse(statusCode: 200, body: Data(prJSON.utf8))
            }
            if path.hasSuffix("/commits/abc123def456/check-runs") {
                return HTTPResponse(statusCode: 200, body: Data(checksJSON.utf8))
            }
            if path.hasSuffix("/issues/418/comments") {
                return HTTPResponse(statusCode: 200, body: Data(commentsJSON.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }

        let client = makeClient(transport: transport)
        let details = try await client.fetchFocusedPRDetails(
            owner: "abraham",
            repo: "right-meow",
            number: 418,
            headSHA: nil
        )

        #expect(details.headRefName == "fix/org-switch-race")
        #expect(details.baseRefName == "main")
        #expect(details.headSHA == "abc123def456")
        #expect(details.mergeableState == .known(.conflicting))
        #expect(details.body == "Fixes pagination race.")
        #expect(details.failingChecks.map(\.name) == ["swift-test (macOS 26)", "lint-check"])
        #expect(details.recentComments.count == 2)
        #expect(details.recentComments[0].authorLogin == "octocat")
        #expect(details.recentComments[0].isAuthorBot == false)
        #expect(details.recentComments[1].isAuthorBot == true)
    }

    @Test("fetchFocusedPRDetails skips PR endpoint when headSHA is already known")
    func focusedPRDetailsWithKnownHeadSHA() async throws {
        let transport = FakeHTTPTransport { request in
            if request.url.path.hasSuffix("/check-runs") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"check_runs":[]}"#.utf8))
            }
            if request.url.path.hasSuffix("/comments") {
                return HTTPResponse(statusCode: 200, body: Data("[]".utf8))
            }
            return HTTPResponse(statusCode: 500)
        }

        let client = makeClient(transport: transport)
        let details = try await client.fetchFocusedPRDetails(
            owner: "abraham",
            repo: "right-meow",
            number: 418,
            headSHA: "known-sha-1"
        )
        #expect(details.headSHA == "known-sha-1")
        #expect(await transport.requests.count == 2)
        #expect(await transport.requests.allSatisfy { !$0.url.path.hasSuffix("/pulls/418") })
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

    @Test("fetchFocusedTaskActors resolves PR author, review requester initiator, and Issue assigner")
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
        let prActors = try await client.fetchFocusedTaskActors(task: prTask, currentUserLogin: "abraham")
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
        let issueActors = try await client.fetchFocusedTaskActors(task: issueTask, currentUserLogin: "abraham")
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
