import Domain
import Foundation
import GitHubAPI
import TestSupport
import Testing

@Suite("GitHubSyncClient Tests")
struct GitHubSyncClientTests {
    private func makeExecutor(
        transport: any HTTPTransport,
        tracker: RateLimitTracker = RateLimitTracker(),
        now: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> GitHubRequestExecutor {
        GitHubRequestExecutor(
            transport: transport,
            rateLimitTracker: tracker,
            tokenProvider: { "test-oauth-token" },
            sleep: { _ in },
            now: { now }
        )
    }

    @Test(
        "Work searches scope Personal with user:<login> and decode PRHealth, direct vs team reviews, and bots"
    )
    func batchedGraphQLWorkQuery() async throws {
        let json = """
            {
              "data": {
                "rateLimit": { "cost": 3, "remaining": 4997, "resetAt": "2026-12-06T15:00:00Z" },
                "authoredPRs": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "__typename": "PullRequest",
                      "number": 418,
                      "title": "Fix org switch race",
                      "url": "https://github.com/abraham/right-meow/pull/418",
                      "state": "OPEN",
                      "isDraft": false,
                      "updatedAt": "2026-12-06T14:00:00Z",
                      "additions": 142,
                      "deletions": 38,
                      "repository": { "name": "right-meow", "owner": { "login": "abraham" } },
                      "author": { "login": "abraham", "__typename": "User" },
                      "mergeable": "CONFLICTING",
                      "mergeStateStatus": "DIRTY",
                      "reviewDecision": "CHANGES_REQUESTED",
                      "reviewRequests": { "nodes": [] },
                      "commits": {
                        "nodes": [
                          {
                            "commit": {
                              "statusCheckRollup": {
                                "state": "FAILURE",
                                "contexts": {
                                  "checkRunCountsByState": [
                                    { "state": "FAILURE", "count": 1 },
                                    { "state": "TIMED_OUT", "count": 1 },
                                    { "state": "SUCCESS", "count": 1 }
                                  ],
                                  "statusContextCountsByState": []
                                }
                              }
                            }
                          }
                        ]
                      },
                      "reviewThreads": { "nodes": [{ "isResolved": false }, { "isResolved": true }] },
                      "comments": {
                        "nodes": [{ "author": { "login": "octocat", "__typename": "User" }, "updatedAt": "2026-12-06T14:05:00Z" }]
                      }
                    }
                  ]
                },
                "assignedPRs": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "__typename": "PullRequest",
                      "number": 419,
                      "title": "Bump deps",
                      "url": "https://github.com/abraham/right-meow/pull/419",
                      "state": "OPEN",
                      "isDraft": true,
                      "updatedAt": "2026-12-06T13:00:00Z",
                      "repository": { "name": "right-meow", "owner": { "login": "abraham" } },
                      "author": { "login": "dependabot", "__typename": "Bot" },
                      "mergeable": "UNKNOWN",
                      "mergeStateStatus": "UNKNOWN",
                      "reviewDecision": null,
                      "reviewRequests": { "nodes": [] },
                      "commits": { "nodes": [] },
                      "reviewThreads": { "nodes": [] },
                      "comments": { "nodes": [] }
                    }
                  ]
                },
                "reviewRequestedPRs": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "__typename": "PullRequest",
                      "number": 420,
                      "title": "Team review PR",
                      "url": "https://github.com/abraham/right-meow/pull/420",
                      "state": "OPEN",
                      "isDraft": false,
                      "updatedAt": "2026-12-06T13:30:00Z",
                      "repository": { "name": "right-meow", "owner": { "login": "abraham" } },
                      "author": { "login": "sara", "__typename": "User" },
                      "mergeable": "MERGEABLE",
                      "mergeStateStatus": "CLEAN",
                      "reviewDecision": "REVIEW_REQUIRED",
                      "reviewRequests": {
                        "nodes": [
                          { "requestedReviewer": { "__typename": "Team", "slug": "platform-core" } }
                        ]
                      },
                      "commits": { "nodes": [{ "commit": { "statusCheckRollup": { "state": "SUCCESS" } } }] },
                      "reviewThreads": { "nodes": [] },
                      "comments": { "nodes": [] }
                    }
                  ]
                },
                "assignedIssues": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "__typename": "Issue",
                      "number": 101,
                      "title": "Add keyboard shortcuts",
                      "url": "https://github.com/abraham/right-meow/issues/101",
                      "state": "OPEN",
                      "updatedAt": "2026-12-06T12:00:00Z",
                      "repository": { "name": "right-meow", "owner": { "login": "abraham" } },
                      "author": { "login": "abraham", "__typename": "User" },
                      "issueDependenciesSummary": { "blockedBy": 2 },
                      "comments": { "nodes": [] }
                    }
                  ]
                },
                "mentionedItems": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": []
                }
              }
            }
            """

        let transport = FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(json.utf8)))
        let tracker = RateLimitTracker()
        let client = GitHubSyncClient(
            executor: makeExecutor(transport: HydratingTransport(transport), tracker: tracker))

        let batch = try await fetchWork(client, scope: .personal(ownerLogin: "abraham"), currentUserLogin: "abraham")

        // Verify GraphQL request carried user:abraham qualifier.
        let sentBody = try #require(await transport.requests.first?.body)
        let sentText = String(decoding: sentBody, as: UTF8.self)
        #expect(sentText.contains("user:abraham"))
        // Personal discovers with one request per search (6).
        #expect(await transport.requests.count == 6)
        #expect(await tracker.snapshot(for: "graphql")?.remaining == 4997)

        // Authored PR #418 health & signals
        let pr418 = try #require(batch.authoredPRs.first)
        #expect(pr418.canonicalID == TaskCanonicalID("pr:abraham/right-meow#418"))
        #expect(pr418.prHealth?.mergeableState == .known(.conflicting))
        #expect(pr418.prHealth?.checksState == .known(.failing(count: 2)))
        #expect(pr418.prHealth?.reviewDecision == .known(.changesRequested))
        #expect(pr418.prHealth?.hasUnresolvedReviewThreads == .known(true))
        #expect(pr418.lastActivityByCurrentUser == false)

        // Assigned PR #419 bot & UNKNOWN mergeable -> .unknown("computing")
        let pr419 = try #require(batch.assignedPRs.first)
        #expect(pr419.isAuthorBot == true)
        #expect(pr419.prHealth?.isDraft == true)
        #expect(pr419.prHealth?.mergeableState == .unknown(reason: "computing"))

        // Review requested via team slug
        let pr420 = try #require(batch.reviewRequestedPRs.first)
        #expect(pr420.sources == [.reviewRequestedViaTeam(teamSlug: "platform-core")])
        #expect(pr420.prHealth?.checksState == .known(.passing))

        // Assigned issue #101
        let issue101 = try #require(batch.assignedIssues.first)
        #expect(issue101.canonicalID == TaskCanonicalID("issue:abraham/right-meow#101"))
        #expect(issue101.lastActivityByCurrentUser == true)
        #expect(issue101.issueMetadata?.openBlockerCount == 2)
    }

    @Test(
        "GraphQL partial FORBIDDEN SAML SSO error returns valid data alongside partialErrors and cursor pagination respects maxGraphQLPages"
    )
    func graphQLPartialErrorsAndPaginationCap() async throws {
        let page1 = """
            {
              "data": {
                "rateLimit": { "cost": 2, "remaining": 4990, "resetAt": "2026-12-06T15:00:00Z" },
                "authoredPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "reviewRequestedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedIssues": {
                  "pageInfo": { "hasNextPage": true, "endCursor": "cursor_1" },
                  "nodes": [
                    {
                      "__typename": "Issue",
                      "number": 1,
                      "title": "First",
                      "url": "https://github.com/acme-org/api/issues/1",
                      "state": "OPEN",
                      "updatedAt": "2026-12-06T12:00:00Z",
                      "repository": { "name": "api", "owner": { "login": "acme-org" } },
                      "author": { "login": "sara", "__typename": "User" },
                      "comments": { "nodes": [] }
                    }
                  ]
                },
                "mentionedItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] }
              },
              "errors": [
                { "type": "FORBIDDEN", "message": "Resource protected by organization SAML enforcement." }
              ]
            }
            """
        let page2 = """
            {
              "data": {
                "rateLimit": { "cost": 1, "remaining": 4989, "resetAt": "2026-12-06T15:00:00Z" },
                "assignedIssues": {
                  "pageInfo": { "hasNextPage": true, "endCursor": "cursor_2" },
                  "nodes": [
                    {
                      "__typename": "Issue",
                      "number": 2,
                      "title": "Second",
                      "url": "https://github.com/acme-org/api/issues/2",
                      "state": "OPEN",
                      "updatedAt": "2026-12-06T12:00:00Z",
                      "repository": { "name": "api", "owner": { "login": "acme-org" } },
                      "author": { "login": "sara", "__typename": "User" },
                      "comments": { "nodes": [] }
                    }
                  ]
                }
              }
            }
            """

        let transport = FakeHTTPTransport { request in
            let body = String(decoding: request.body ?? Data(), as: UTF8.self)
            return HTTPResponse(statusCode: 200, body: Data((body.contains("cursor_1") ? page2 : page1).utf8))
        }
        let client = GitHubSyncClient(
            executor: makeExecutor(transport: HydratingTransport(transport)), maxGraphQLPages: 2)

        let batch = try await fetchWork(
            client,
            scope: .organization(login: "acme-org"), currentUserLogin: "abraham")
        #expect(batch.assignedIssues.map(\.number) == [1, 2])
        #expect(batch.isTruncatedBySource[.assignedIssue] == true)
        #expect(batch.partialErrors == [.ssoRequired(organization: "acme-org", authorizationURL: nil)])
    }

    @Test("A null GraphQL alias is marked truncated so its cached slice is not pruned")
    func nullAliasIsMarkedTruncated() async throws {
        let json = """
            {
              "data": {
                "authoredPRs": null,
                "assignedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "reviewRequestedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedIssues": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "mentionedItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] }
              },
              "errors": [
                { "type": "SERVICE_UNAVAILABLE", "message": "Search timed out.", "path": ["authoredPRs"] }
              ]
            }
            """
        let transport = FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(json.utf8)))
        let client = GitHubSyncClient(executor: makeExecutor(transport: HydratingTransport(transport)))

        let batch = try await fetchWork(
            client,
            scope: .organization(login: "acme-org"), currentUserLogin: "abraham")
        #expect(batch.authoredPRs.isEmpty)
        #expect(batch.isTruncatedBySource[.authoredPR] == true)
        #expect(batch.isTruncatedBySource[.assignedPR] == false)
        #expect(!batch.partialErrors.isEmpty)
    }

    @Test("A work search that times out (HTTP 502) becomes a partial warning while the other searches still sync")
    func failedWorkSearchIsPartial() async throws {
        let json = """
            {
              "data": {
                "rateLimit": { "cost": 1, "remaining": 4990, "resetAt": "2026-12-06T15:00:00Z" },
                "assignedIssues": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "__typename": "Issue",
                      "number": 7,
                      "title": "Still synced",
                      "url": "https://github.com/abraham/right-meow/issues/7",
                      "state": "OPEN",
                      "updatedAt": "2026-12-06T12:00:00Z",
                      "repository": { "name": "right-meow", "owner": { "login": "abraham" } },
                      "author": { "login": "abraham", "__typename": "User" }
                    }
                  ]
                }
              }
            }
            """
        let transport = FakeHTTPTransport { request in
            let body = String(decoding: request.body ?? Data(), as: UTF8.self)
            return body.contains("namespaceItems:")
                ? HTTPResponse(statusCode: 502)
                : HTTPResponse(statusCode: 200, body: Data(json.utf8))
        }
        let client = GitHubSyncClient(executor: makeExecutor(transport: HydratingTransport(transport)))

        let batch = try await fetchWork(
            client,
            scope: .personal(ownerLogin: "abraham"), currentUserLogin: "abraham")
        #expect(batch.assignedIssues.map(\.number) == [7])
        #expect(batch.isTruncatedBySource[.ownedRepo] == true)
        #expect(batch.isTruncatedBySource[.assignedIssue] == false)
        #expect(
            batch.partialErrors.contains {
                if case .serverError(statusCode: 502, _) = $0 { return true }
                return false
            })
    }

    @Test("Project Status is queried only with read:project, and PR labels and statuses map to workflow metadata")
    func projectStatusRequiresReadProjectScope() async throws {
        let json = """
            {
              "data": {
                "authoredPRs": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "__typename": "PullRequest",
                      "number": 9,
                      "title": "Parked PR",
                      "url": "https://github.com/acme-org/api/pull/9",
                      "state": "OPEN",
                      "isDraft": false,
                      "updatedAt": "2026-12-06T12:00:00Z",
                      "repository": { "name": "api", "owner": { "login": "acme-org" } },
                      "author": { "login": "abraham", "__typename": "User" },
                      "labels": { "nodes": [{ "name": "status: backlog" }] },
                      "projectItems": { "nodes": [{ "status": { "name": "Backlog" } }, { "status": {} }, null] }
                    }
                  ]
                },
                "assignedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "reviewRequestedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedIssues": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "mentionedItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] }
              }
            }
            """
        func sentQuery(grantedScopes: [String]) async throws -> (query: String, batch: WorkspaceWorkBatch) {
            let transport = HydratingTransport(
                FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(json.utf8))))
            let client = GitHubSyncClient(
                executor: makeExecutor(transport: transport), grantedScopes: { grantedScopes })
            let batch = try await fetchWork(
                client, scope: .organization(login: "acme-org"), currentUserLogin: "abraham")
            return (try #require(await transport.hydrationQueries.first), batch)
        }

        let withScope = try await sentQuery(grantedScopes: ["repo", "read:project"])
        #expect(withScope.query.contains("projectItems"))
        #expect(
            withScope.batch.authoredPRs.first?.workflow
                == WorkflowMetadata(labels: ["status: backlog"], projectStatuses: ["Backlog"]))

        // Tokens from before read:project must never request projectItems (GitHub would null the whole node).
        let legacy = try await sentQuery(grantedScopes: ["repo", "notifications", "read:org"])
        #expect(!legacy.query.contains("projectItems"))
        #expect(legacy.query.contains("labels(first: 20)"))
    }

    @Test(
        "Conditional REST GET /notifications sends If-Modified-Since, returns .notModified on 304, and canonicalizes PR/Issue/Discussion subjects"
    )
    func notificationsConditionalAndCanonicalization() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let notifJSON = """
            [
              {
                "id": "thread_1",
                "reason": "mention",
                "unread": true,
                "updated_at": "2026-12-06T14:00:00Z",
                "subject": {
                  "title": "Fix pagination race",
                  "url": "https://api.github.com/repos/abraham/right-meow/pulls/418",
                  "type": "PullRequest"
                },
                "repository": {
                  "name": "right-meow",
                  "html_url": "https://github.com/abraham/right-meow",
                  "owner": { "login": "abraham" }
                }
              },
              {
                "id": "thread_2",
                "reason": "subscribed",
                "unread": true,
                "updated_at": "2026-12-06T13:00:00Z",
                "subject": {
                  "title": "Release v1.0 discussion",
                  "url": null,
                  "type": "Discussion"
                },
                "repository": {
                  "name": "right-meow",
                  "html_url": "https://github.com/abraham/right-meow",
                  "owner": { "login": "abraham" }
                }
              }
            ]
            """

        let transport = FakeHTTPTransport(responses: [
            HTTPResponse(
                statusCode: 200,
                headers: [
                    "Last-Modified": "Sun, 06 Dec 2026 14:00:00 GMT",
                    "X-Poll-Interval": "90",
                    "ETag": "\"notif-v1\"",
                ],
                body: Data(notifJSON.utf8)
            ),
            HTTPResponse(statusCode: 304),
        ])
        let client = GitHubSyncClient(executor: makeExecutor(transport: transport, now: now), now: { now })

        let first = try await client.fetchNotifications(validator: nil)
        guard case .modified(let page, let validator) = first else {
            Issue.record("Expected .modified on first fetch")
            return
        }
        #expect(page.items.count == 2)
        #expect(page.items[0].canonicalID == TaskCanonicalID("pr:abraham/right-meow#418"))
        #expect(page.items[0].url == URL(string: "https://github.com/abraham/right-meow/pull/418"))
        #expect(page.items[0].notificationThreadID == "thread_1")
        #expect(page.items[0].sources.contains(.directMention))
        #expect(page.items[1].canonicalID == TaskCanonicalID("notif:thread_2"))
        #expect(page.items[1].kind == .notificationOnly)
        #expect(validator?.pollIntervalSeconds == 90)
        #expect(validator?.nextEligibleAt == now.addingTimeInterval(90))

        // Second call sends If-Modified-Since & ETag and receives 304.
        let second = try await client.fetchNotifications(validator: validator)
        if case .notModified = second {
            #expect(true)
        } else {
            Issue.record("Expected .notModified on 304 response")
        }
        let secondHeaders = try #require(await transport.requests.last?.headers)
        #expect(secondHeaders["If-Modified-Since"] == "Sun, 06 Dec 2026 14:00:00 GMT")
        #expect(secondHeaders["If-None-Match"] == "\"notif-v1\"")
    }

    @Test(
        "GET /agents/tasks filters by scope, links PR artifacts, handles unknown future states, and tightens TTL when active"
    )
    func copilotTasksMappingAndTTL() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let tasksJSON = """
            {
              "tasks": [
                {
                  "id": "task-1",
                  "name": "Add Retry-After parsing",
                  "state": "waiting_for_user",
                  "html_url": "https://github.com/acme-org/api/copilot/tasks/task-1",
                  "artifacts": [
                    { "provider": "github", "type": "pull", "data": { "id": 892 } }
                  ],
                  "updated_at": "2026-12-06T14:10:00Z"
                },
                {
                  "id": "task-2",
                  "name": "Standalone planning task",
                  "state": "in_progress",
                  "url": "https://api.github.com/agents/repos/acme-org/api/tasks/task-2",
                  "artifacts": [],
                  "updated_at": "2026-12-06T14:11:00Z"
                },
                {
                  "id": "task-3",
                  "name": "Future state task",
                  "state": "needs_approval_v2",
                  "html_url": "https://github.com/acme-org/api/copilot/tasks/task-3",
                  "artifacts": [],
                  "updated_at": "2026-12-06T14:12:00Z"
                },
                {
                  "id": "task-other-org",
                  "name": "Should be filtered out",
                  "state": "waiting_for_user",
                  "html_url": "https://github.com/other-org/repo/copilot/tasks/task-other-org",
                  "artifacts": [],
                  "updated_at": "2026-12-06T14:12:00Z"
                }
              ]
            }
            """

        let transport = FakeHTTPTransport(responses: [
            HTTPResponse(statusCode: 200, headers: ["ETag": "\"cop-1\""], body: Data(tasksJSON.utf8))
        ])
        let client = GitHubSyncClient(executor: makeExecutor(transport: transport, now: now), now: { now })

        let response = try await client.fetchCopilotTasks(scope: .organization(login: "acme-org"), validator: nil)
        guard case .modified(let page, let validator) = response else {
            Issue.record("Expected .modified")
            return
        }

        #expect(page.items.count == 3)
        // task-1 linked to PR #892 merges into canonical PR key!
        #expect(page.items[0].canonicalID == TaskCanonicalID("pr:acme-org/api#892"))
        #expect(page.items[0].kind == .pullRequest)
        #expect(page.items[0].copilotState == .waitingForUser)
        #expect(page.items[0].linkedPRNumber == 892)
        // task-2 standalone without PR
        #expect(page.items[1].canonicalID == TaskCanonicalID("copilot:task-2"))
        #expect(page.items[1].kind == .copilotSession)
        #expect(page.items[1].copilotState == .inProgress)
        // task-3 unknown future state decodes leniently without crashing
        #expect(page.items[2].copilotState == .unknown)
        // Active in_progress session tightens poll interval to 15s
        #expect(validator?.pollIntervalSeconds == 15)
    }

    @Test("Idempotent reads retry transient 503 twice and succeed on attempt 3, while 429 never retries")
    func transientRetryAndRateLimitNoRetry() async throws {
        let retryTransport = FakeHTTPTransport(responses: [
            HTTPResponse(statusCode: 503),
            HTTPResponse(statusCode: 503),
            HTTPResponse(statusCode: 200, body: Data("[]".utf8)),
        ])
        let retryClient = GitHubSyncClient(executor: makeExecutor(transport: retryTransport))
        let res = try await retryClient.fetchNotifications(validator: nil)
        if case .modified(let page, _) = res {
            #expect(page.items.isEmpty)
        } else {
            Issue.record("Expected .modified after retries")
        }
        #expect(await retryTransport.requests.count == 3)

        let rateLimitTransport = FakeHTTPTransport(responses: [
            HTTPResponse(
                statusCode: 429, headers: ["Retry-After": "60"], body: Data(#"{"message":"Secondary rate limit"}"#.utf8)
            )
        ])
        let rlClient = GitHubSyncClient(executor: makeExecutor(transport: rateLimitTransport))
        await #expect(throws: GitHubAPIError.self) {
            _ = try await rlClient.fetchNotifications(validator: nil)
        }
        #expect(await rateLimitTransport.requests.count == 1)
    }

    @Test(
        "GraphQL org query verifies org:<login>, direct user review request, mentionedItems, and throws on data-less GraphQL errors"
    )
    func graphQLDirectReviewMentionsAndFatalError() async throws {
        let okJSON = """
            {
              "data": {
                "rateLimit": { "cost": 2, "remaining": 4995, "resetAt": "2026-12-06T15:00:00Z" },
                "authoredPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "reviewRequestedPRs": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "__typename": "PullRequest",
                      "number": 501,
                      "title": "Direct review PR",
                      "url": "https://github.com/acme-org/api/pull/501",
                      "state": "OPEN",
                      "isDraft": false,
                      "updatedAt": "2026-12-06T14:00:00Z",
                      "repository": { "name": "api", "owner": { "login": "acme-org" } },
                      "author": { "login": "sara", "__typename": "User" },
                      "mergeable": "MERGEABLE",
                      "mergeStateStatus": "BEHIND",
                      "reviewDecision": "APPROVED",
                      "reviewRequests": {
                        "nodes": [
                          { "requestedReviewer": { "__typename": "User", "login": "ABRAHAM" } },
                          { "requestedReviewer": { "__typename": "Team", "slug": "backend" } }
                        ]
                      },
                      "commits": {
                        "nodes": [
                          {
                            "commit": {
                              "statusCheckRollup": {
                                "state": "ERROR",
                                "contexts": {
                                  "checkRunCountsByState": [],
                                  "statusContextCountsByState": [{ "state": "ERROR", "count": 1 }]
                                }
                              }
                            }
                          }
                        ]
                      },
                      "reviewThreads": { "nodes": [{ "isResolved": true }] },
                      "comments": { "nodes": [] }
                    }
                  ]
                },
                "assignedIssues": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "mentionedItems": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "__typename": "Issue",
                      "number": 884,
                      "title": "Webhook 0-byte payload",
                      "url": "https://github.com/acme-org/api/issues/884",
                      "state": "OPEN",
                      "updatedAt": "2026-12-06T14:15:00Z",
                      "repository": { "name": "api", "owner": { "login": "acme-org" } },
                      "author": { "login": "sara", "__typename": "User" },
                      "comments": { "nodes": [] }
                    }
                  ]
                }
              }
            }
            """
        let fatalGraphQLError = """
            {
              "data": null,
              "errors": [{ "type": "RATE_LIMITED", "message": "API rate limit exceeded" }]
            }
            """

        let transport = FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(okJSON.utf8)))
        let client = GitHubSyncClient(executor: makeExecutor(transport: HydratingTransport(transport)))

        let batch = try await fetchWork(
            client,
            scope: .organization(login: "acme-org"), currentUserLogin: "abraham")
        let sentBody = try #require(await transport.requests.first?.body)
        #expect(String(decoding: sentBody, as: UTF8.self).contains("org:acme-org"))

        let pr501 = try #require(batch.reviewRequestedPRs.first)
        #expect(pr501.sources == [.reviewRequestedDirectly])
        #expect(pr501.prHealth?.mergeableState == .known(.behind))
        #expect(pr501.prHealth?.reviewDecision == .known(.approved))
        #expect(pr501.prHealth?.checksState == .known(.failing(count: 1)))
        #expect(pr501.prHealth?.hasUnresolvedReviewThreads == .known(false))

        let issue884 = try #require(batch.mentionedItems.first)
        #expect(issue884.canonicalID == TaskCanonicalID("issue:acme-org/api#884"))
        #expect(issue884.sources == [.directMention])

        // Data-less GraphQL errors on every search throw the mapped error.
        let fatalClient = GitHubSyncClient(
            executor: makeExecutor(
                transport: FakeHTTPTransport(
                    response: HTTPResponse(statusCode: 200, body: Data(fatalGraphQLError.utf8)))))
        await #expect(throws: GitHubAPIError.rateLimited(resource: "graphql", resetAt: nil, isSecondary: false)) {
            _ = try await fetchWork(
                fatalClient,
                scope: .organization(login: "acme-org"), currentUserLogin: "abraham")
        }
    }

    @Test(
        "GET /notifications clamps X-Poll-Interval to 60s, canonicalizes Issue URLs, and marks isTruncated at maxRESTPages"
    )
    func notificationsPaginationAndPollClamp() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let page1 = """
            [
              {
                "id": "t1",
                "reason": "assign",
                "unread": true,
                "updated_at": "2026-12-06T14:00:00Z",
                "subject": {
                  "title": "Issue 884",
                  "url": "https://api.github.com/repos/acme-org/payments/issues/884",
                  "type": "Issue"
                },
                "repository": { "name": "payments", "owner": { "login": "acme-org" } }
              }
            ]
            """
        let page2 = """
            [
              {
                "id": "t2",
                "reason": "review_requested",
                "unread": true,
                "updated_at": "2026-12-06T14:01:00Z",
                "subject": {
                  "title": "PR 900",
                  "url": "https://api.github.com/repos/acme-org/payments/pulls/900",
                  "type": "PullRequest"
                },
                "repository": { "name": "payments", "owner": { "login": "acme-org" } }
              }
            ]
            """

        let transport = FakeHTTPTransport(responses: [
            HTTPResponse(
                statusCode: 200,
                headers: [
                    "X-Poll-Interval": "15",
                    "Link": #"<https://api.github.com/notifications?page=2>; rel="next""#,
                ],
                body: Data(page1.utf8)
            ),
            HTTPResponse(
                statusCode: 200,
                headers: [
                    "Link": #"<https://api.github.com/notifications?page=3>; rel="next""#
                ],
                body: Data(page2.utf8)
            ),
        ])
        let client = GitHubSyncClient(
            executor: makeExecutor(transport: transport, now: now), maxRESTPages: 2, now: { now })

        let res = try await client.fetchNotifications(validator: nil)
        guard case .modified(let page, let validator) = res else {
            Issue.record("Expected .modified")
            return
        }
        #expect(page.pagesFetched == 2)
        #expect(page.isTruncated == true)
        #expect(page.items.count == 2)
        #expect(page.items[0].canonicalID == TaskCanonicalID("issue:acme-org/payments#884"))
        #expect(page.items[0].kind == .issue)
        #expect(page.items[0].url == URL(string: "https://github.com/acme-org/payments/issues/884"))
        #expect(page.items[1].sources == [.unreadNotification(reason: .reviewRequested)])
        #expect(!page.items[1].sources.contains(.reviewRequestedDirectly))
        // X-Poll-Interval: 15 clamped up to 60s minimum.
        #expect(validator?.pollIntervalSeconds == 60)
    }

    @Test("GET /agents/tasks handles 304, 30s idle TTL, top-level array payload, and 403/404 errors without retrying")
    func copilotTasks304ArrayAndErrors() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let arrayPayload = """
            [
              {
                "id": "task-done",
                "prompt": "Fix lint",
                "state": "completed",
                "repository": { "full_name": "abraham/right-meow" },
                "updated_at": "2026-12-06T14:00:00Z"
              }
            ]
            """

        let transport = FakeHTTPTransport(responses: [
            HTTPResponse(statusCode: 200, headers: ["ETag": "\"et-1\""], body: Data(arrayPayload.utf8)),
            HTTPResponse(statusCode: 304),
            HTTPResponse(statusCode: 404, body: Data(#"{"message":"Not Found"}"#.utf8)),
        ])
        let client = GitHubSyncClient(executor: makeExecutor(transport: transport, now: now), now: { now })
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")

        let first = try await client.fetchCopilotTasks(scope: scope, validator: nil)
        guard case .modified(let page, let validator) = first else {
            Issue.record("Expected .modified")
            return
        }
        #expect(page.items.count == 1)
        #expect(page.items[0].copilotState == .completed)
        #expect(validator?.pollIntervalSeconds == 30)

        let second = try await client.fetchCopilotTasks(scope: scope, validator: validator)
        if case .notModified = second {
            #expect(true)
        } else {
            Issue.record("Expected .notModified")
        }
        #expect(await transport.requests[1].headers["If-None-Match"] == "\"et-1\"")

        await #expect(throws: GitHubAPIError.notFound(path: "GET /agents/tasks")) {
            _ = try await client.fetchCopilotTasks(scope: scope, validator: nil)
        }
        #expect(await transport.requests.count == 3)
    }

    @Test(
        "GET /agents/tasks decodes numeric repository.owner without login and reports specific DecodingError details on malformed payloads"
    )
    func copilotTasksOwnerIDOnlyAndDecodingErrorDetails() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let realShapePayload = """
            {
              "tasks": [
                {
                  "id": "task-id-only-owner",
                  "name": "Completed cloud task",
                  "state": "completed",
                  "archived_at": null,
                  "repository": {
                    "id": 1296269,
                    "owner": { "id": 1 }
                  },
                  "artifacts": [
                    { "provider": "github", "type": "pull", "data": { "id": 42, "global_id": "PR_kwDOAA" } }
                  ],
                  "created_at": "2026-12-06T13:00:00Z",
                  "updated_at": "2026-12-06T14:00:00Z"
                },
                {
                  "id": "task-archived",
                  "name": "Archived task",
                  "state": "completed",
                  "archived_at": "2026-12-06T14:05:00Z",
                  "html_url": "https://github.com/abraham/right-meow/copilot/tasks/task-archived",
                  "updated_at": "2026-12-06T14:05:00Z"
                }
              ]
            }
            """
        let malformedPayload = """
            {
              "tasks": [
                { "name": "Missing required id field" }
              ]
            }
            """

        let transport = FakeHTTPTransport(responses: [
            HTTPResponse(statusCode: 200, body: Data(realShapePayload.utf8)),
            HTTPResponse(statusCode: 200, body: Data(malformedPayload.utf8)),
        ])
        let client = GitHubSyncClient(executor: makeExecutor(transport: transport, now: now), now: { now })
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")

        let okResponse = try await client.fetchCopilotTasks(scope: scope, validator: nil)
        guard case .modified(let page, _) = okResponse else {
            Issue.record("Expected .modified for valid real-shape payload")
            return
        }
        // Numeric-only repo/owner without URL or login and archived tasks are skipped cleanly rather than failing sync.
        #expect(page.items.isEmpty)

        do {
            _ = try await client.fetchCopilotTasks(scope: scope, validator: nil)
            Issue.record("Expected GitHubAPIError.decoding for malformed payload")
        } catch GitHubAPIError.decoding(let endpoint, let message) {
            #expect(endpoint == "GET /agents/tasks")
            #expect(message.contains("Missing key 'id'"))
            #expect(message.contains("tasks[0]"))
        }
    }

    @Test("GitHubRequestExecutor rejects missing token without sending HTTP and never retries non-idempotent writes")
    func executorAuthAndNoWriteRetry() async throws {
        let transport = FakeHTTPTransport(responses: [HTTPResponse(statusCode: 503)])
        let noTokenExecutor = GitHubRequestExecutor(
            transport: transport,
            tokenProvider: { nil },
            sleep: { _ in }
        )
        await #expect(throws: GitHubAPIError.unauthorized(message: "Missing GitHub OAuth token.")) {
            _ = try await noTokenExecutor.execute(
                method: "GET",
                url: URL(string: "https://api.github.com/notifications")!,
                operation: "GET /notifications",
                isIdempotentRead: true
            )
        }
        #expect(await transport.requests.isEmpty)

        // Non-idempotent write makes strictly 1 attempt on 503 (never duplicates mutations).
        let writeExecutor = makeExecutor(transport: transport)
        await #expect(throws: GitHubAPIError.serverError(statusCode: 503, message: "HTTP 503")) {
            _ = try await writeExecutor.execute(
                method: "POST",
                url: URL(string: "https://api.github.com/repos/a/b/issues/1/comments")!,
                operation: "POST /repos/a/b/issues/1/comments",
                body: Data(#"{"body":"hi"}"#.utf8),
                isIdempotentRead: false
            )
        }
        #expect(await transport.requests.count == 1)
    }

    @Test(
        "Archived repositories are excluded from GraphQL search queries, work nodes, notifications, Copilot tasks, and workspace repos"
    )
    func excludesArchivedRepositoriesAcrossAllSources() async throws {
        let graphqlJSON = """
            {
              "data": {
                "rateLimit": { "cost": 1, "remaining": 4999, "resetAt": "2026-12-06T15:00:00Z" },
                "authoredPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "reviewRequestedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedIssues": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "__typename": "Issue",
                      "number": 1,
                      "title": "Archived repo issue",
                      "url": "https://github.com/abraham/old-archived/issues/1",
                      "state": "OPEN",
                      "updatedAt": "2026-12-06T14:00:00Z",
                      "repository": { "name": "old-archived", "isArchived": true, "owner": { "login": "abraham" } },
                      "author": { "login": "abraham", "__typename": "User" },
                      "comments": { "nodes": [] }
                    },
                    {
                      "__typename": "Issue",
                      "number": 2,
                      "title": "Active repo issue",
                      "url": "https://github.com/abraham/right-meow/issues/2",
                      "state": "OPEN",
                      "updatedAt": "2026-12-06T14:05:00Z",
                      "repository": { "name": "right-meow", "isArchived": false, "owner": { "login": "abraham" } },
                      "author": { "login": "abraham", "__typename": "User" },
                      "comments": { "nodes": [] }
                    }
                  ]
                },
                "mentionedItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] }
              }
            }
            """

        let notificationsJSON = """
            [
              {
                "id": "n-archived",
                "reason": "mention",
                "unread": true,
                "updated_at": "2026-12-06T14:00:00Z",
                "subject": {
                  "title": "Old mention",
                  "url": "https://api.github.com/repos/abraham/old-archived/issues/1",
                  "type": "Issue"
                },
                "repository": { "name": "old-archived", "archived": true, "owner": { "login": "abraham" } }
              },
              {
                "id": "n-active",
                "reason": "mention",
                "unread": true,
                "updated_at": "2026-12-06T14:05:00Z",
                "subject": {
                  "title": "Active mention",
                  "url": "https://api.github.com/repos/abraham/right-meow/issues/2",
                  "type": "Issue"
                },
                "repository": { "name": "right-meow", "archived": false, "owner": { "login": "abraham" } }
              }
            ]
            """

        let copilotJSON = """
            {
              "tasks": [
                {
                  "id": "cp-archived",
                  "name": "Archived session",
                  "state": "waiting_for_user",
                  "repository": { "name": "old-archived", "archived": true, "owner": { "login": "abraham" } },
                  "updated_at": "2026-12-06T14:00:00Z"
                },
                {
                  "id": "cp-active",
                  "name": "Active session",
                  "state": "waiting_for_user",
                  "repository": { "name": "right-meow", "archived": false, "owner": { "login": "abraham" } },
                  "updated_at": "2026-12-06T14:05:00Z"
                }
              ]
            }
            """

        let reposJSON = """
            [
              { "name": "old-archived", "owner": { "login": "abraham" }, "default_branch": "main", "private": false, "archived": true },
              { "name": "right-meow", "owner": { "login": "abraham" }, "default_branch": "main", "private": false, "archived": false }
            ]
            """

        let transport = FakeHTTPTransport { request in
            let json =
                switch request.url.path {
                case let path where path.hasSuffix("/graphql"): graphqlJSON
                case let path where path.hasSuffix("/notifications"): notificationsJSON
                case let path where path.hasSuffix("/agents/tasks"): copilotJSON
                default: reposJSON
                }
            return HTTPResponse(statusCode: 200, body: Data(json.utf8))
        }
        let client = GitHubSyncClient(executor: makeExecutor(transport: HydratingTransport(transport)))
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")

        let work = try await fetchWork(client, scope: scope, currentUserLogin: "abraham")
        let sentBody = String(decoding: try #require(await transport.requests.first?.body), as: UTF8.self)
        #expect(sentBody.contains("archived:false"))
        #expect(work.assignedIssues.map(\.repoName) == ["right-meow"])

        if case .modified(let notifs, _) = try await client.fetchNotifications(validator: nil) {
            #expect(notifs.items.map(\.repoName) == ["right-meow"])
        } else {
            Issue.record("Expected .modified notifications")
        }

        if case .modified(let tasks, _) = try await client.fetchCopilotTasks(scope: scope, validator: nil) {
            #expect(tasks.items.map(\.repoName) == ["right-meow"])
        } else {
            Issue.record("Expected .modified copilot tasks")
        }

        if case .modified(let repos, _) = try await client.fetchWorkspaceRepositories(scope: scope, validator: nil) {
            #expect(repos.map(\.name) == ["right-meow"])
        } else {
            Issue.record("Expected .modified workspace repositories")
        }
    }

    @Test("GraphQL workspace work query requests and decodes issue labels, issueType, and nested parent chain")
    func graphQLDecodesIssueEpicMetadataAndParentChain() async throws {
        let json = """
            {
              "data": {
                "rateLimit": { "cost": 3, "remaining": 4997, "resetAt": "2026-12-06T15:00:00Z" },
                "authoredPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "reviewRequestedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedIssues": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "__typename": "Issue",
                      "number": 10,
                      "title": "Q4 Roadmap",
                      "url": "https://github.com/acme-org/roadmap/issues/10",
                      "state": "OPEN",
                      "updatedAt": "2026-12-06T12:00:00Z",
                      "repository": { "name": "roadmap", "owner": { "login": "acme-org" } },
                      "author": { "login": "abraham", "__typename": "User" },
                      "issueType": { "name": "Epic" },
                      "labels": { "nodes": [{ "name": "priority" }] },
                      "parent": null,
                      "comments": { "nodes": [] }
                    },
                    {
                      "__typename": "Issue",
                      "number": 42,
                      "title": "Implement webhook parser",
                      "url": "https://github.com/acme-org/api/issues/42",
                      "state": "OPEN",
                      "updatedAt": "2026-12-06T12:30:00Z",
                      "repository": { "name": "api", "owner": { "login": "acme-org" } },
                      "author": { "login": "sara", "__typename": "User" },
                      "issueType": { "name": "Task" },
                      "labels": { "nodes": [{ "name": "backend" }] },
                      "parent": {
                        "number": 25,
                        "repository": { "name": "api", "owner": { "login": "acme-org" } },
                        "parent": {
                          "number": 10,
                          "repository": { "name": "roadmap", "owner": { "login": "acme-org" } },
                          "parent": null
                        }
                      },
                      "comments": { "nodes": [] }
                    }
                  ]
                },
                "mentionedItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] }
              }
            }
            """

        let transport = HydratingTransport(
            FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(json.utf8))))
        let client = GitHubSyncClient(executor: makeExecutor(transport: transport))

        let batch = try await fetchWork(client, scope: .organization(login: "acme-org"), currentUserLogin: "abraham")

        // Issue fields are hydrated by node ID, not searched.
        let sentText = try #require(await transport.hydrationQueries.first { $0.contains("... on Issue") })
        #expect(sentText.contains("issueType"))
        #expect(sentText.contains("labels(first: 20)"))
        #expect(sentText.contains("parent {"))

        let epic = try #require(batch.assignedIssues.first { $0.number == 10 })
        #expect(epic.issueMetadata?.isEpic == true)
        #expect(epic.issueMetadata?.issueType == "Epic")
        #expect(epic.issueMetadata?.labels == ["priority"])
        #expect(epic.issueMetadata?.ancestorIssueIDs.isEmpty == true)

        let subIssue = try #require(batch.assignedIssues.first { $0.number == 42 })
        #expect(subIssue.issueMetadata?.isEpic == false)
        #expect(
            subIssue.issueMetadata?.ancestorIssueIDs == [
                TaskCanonicalID("issue:acme-org/api#25"),
                TaskCanonicalID("issue:acme-org/roadmap#10"),
            ])
    }

    @Test(
        "Personal workspace queries namespaceItems for all open issues and PRs in user:<login>, while organization workspace omits it"
    )
    func personalNamespaceItemsQueryAndOrgExclusion() async throws {
        let personalJSON = """
            {
              "data": {
                "rateLimit": { "cost": 3, "remaining": 4997, "resetAt": "2026-12-06T15:00:00Z" },
                "authoredPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "reviewRequestedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedIssues": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "mentionedItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "namespaceItems": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "__typename": "Issue",
                      "number": 301,
                      "title": "External bug report",
                      "url": "https://github.com/abraham/right-meow/issues/301",
                      "state": "OPEN",
                      "updatedAt": "2026-12-06T14:00:00Z",
                      "repository": { "name": "right-meow", "owner": { "login": "abraham" } },
                      "author": { "login": "sara", "__typename": "User" },
                      "comments": { "nodes": [] }
                    },
                    {
                      "__typename": "PullRequest",
                      "number": 302,
                      "title": "External PR",
                      "url": "https://github.com/abraham/right-meow/pull/302",
                      "state": "OPEN",
                      "isDraft": false,
                      "updatedAt": "2026-12-06T14:05:00Z",
                      "repository": { "name": "right-meow", "owner": { "login": "abraham" } },
                      "author": { "login": "sara", "__typename": "User" },
                      "mergeable": "MERGEABLE",
                      "mergeStateStatus": "CLEAN",
                      "reviewDecision": "REVIEW_REQUIRED",
                      "reviewRequests": { "nodes": [] },
                      "commits": { "nodes": [] },
                      "reviewThreads": { "nodes": [] },
                      "comments": { "nodes": [] }
                    }
                  ]
                }
              }
            }
            """
        let orgJSON = """
            {
              "data": {
                "rateLimit": { "cost": 2, "remaining": 4995, "resetAt": "2026-12-06T15:00:00Z" },
                "authoredPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "reviewRequestedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedIssues": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "mentionedItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] }
              }
            }
            """

        func sentBodies(_ transport: FakeHTTPTransport) async -> [String] {
            await transport.requests.map { String(decoding: $0.body ?? Data(), as: UTF8.self) }
        }
        let personalTransport = FakeHTTPTransport(
            response: HTTPResponse(statusCode: 200, body: Data(personalJSON.utf8)))
        let personalBatch = try await fetchWork(
            GitHubSyncClient(executor: makeExecutor(transport: HydratingTransport(personalTransport))),
            scope: .personal(ownerLogin: "abraham"), currentUserLogin: "abraham")
        let namespaceSent = try #require(await sentBodies(personalTransport).first { $0.contains("namespaceItems:") })
        #expect(namespaceSent.contains("is:open archived:false user:abraham sort:updated-desc"))
        #expect(personalBatch.namespaceItems.count == 2)
        #expect(personalBatch.namespaceItems.allSatisfy { $0.sources == [.ownedRepository] })
        #expect(personalBatch.namespaceItems.map(\.kind) == [.issue, .pullRequest])

        let orgTransport = FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(orgJSON.utf8)))
        let orgBatch = try await fetchWork(
            GitHubSyncClient(executor: makeExecutor(transport: HydratingTransport(orgTransport))),
            scope: .organization(login: "acme-org"), currentUserLogin: "abraham")
        #expect(await sentBodies(orgTransport).allSatisfy { !$0.contains("namespaceItems:") })
        #expect(orgBatch.namespaceItems.isEmpty)
    }

    @Test(
        "PR checkSuites count ACTION_REQUIRED workflow runs only when viewerPermission grants write access and ignore non-workflow suites"
    )
    func workflowsAwaitingApprovalMapping() async throws {
        let json = """
            {
              "data": {
                "rateLimit": { "cost": 1, "remaining": 4999, "resetAt": "2026-12-06T15:00:00Z" },
                "authoredPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "reviewRequestedPRs": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "__typename": "PullRequest",
                      "number": 510,
                      "title": "Copilot PR with pending workflows",
                      "url": "https://github.com/acme-org/api/pull/510",
                      "state": "OPEN",
                      "isDraft": true,
                      "updatedAt": "2026-12-06T14:00:00Z",
                      "repository": { "name": "api", "owner": { "login": "acme-org" }, "viewerPermission": "WRITE" },
                      "author": { "login": "copilot-swe-agent", "__typename": "Bot" },
                      "mergeable": "MERGEABLE",
                      "mergeStateStatus": "CLEAN",
                      "reviewDecision": null,
                      "reviewRequests": { "nodes": [] },
                      "commits": {
                        "nodes": [
                          {
                            "commit": {
                              "statusCheckRollup": null,
                              "checkSuites": {
                                "nodes": [
                                  { "conclusion": "ACTION_REQUIRED", "workflowRun": { "databaseId": 1001 } },
                                  { "conclusion": "ACTION_REQUIRED", "workflowRun": { "databaseId": 1002 } },
                                  { "conclusion": "ACTION_REQUIRED", "workflowRun": null },
                                  { "conclusion": "SUCCESS", "workflowRun": { "databaseId": 1003 } }
                                ]
                              }
                            }
                          }
                        ]
                      },
                      "reviewThreads": { "nodes": [] },
                      "comments": { "nodes": [] }
                    },
                    {
                      "__typename": "PullRequest",
                      "number": 511,
                      "title": "Read-only repo PR",
                      "url": "https://github.com/acme-org/readonly/pull/511",
                      "state": "OPEN",
                      "isDraft": false,
                      "updatedAt": "2026-12-06T14:00:00Z",
                      "repository": { "name": "readonly", "owner": { "login": "acme-org" }, "viewerPermission": "READ" },
                      "author": { "login": "contributor", "__typename": "User" },
                      "mergeable": "MERGEABLE",
                      "mergeStateStatus": "CLEAN",
                      "reviewDecision": null,
                      "reviewRequests": { "nodes": [] },
                      "commits": {
                        "nodes": [
                          {
                            "commit": {
                              "statusCheckRollup": null,
                              "checkSuites": {
                                "nodes": [
                                  { "conclusion": "ACTION_REQUIRED", "workflowRun": { "databaseId": 2001 } }
                                ]
                              }
                            }
                          }
                        ]
                      },
                      "reviewThreads": { "nodes": [] },
                      "comments": { "nodes": [] }
                    }
                  ]
                },
                "assignedIssues": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "mentionedItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] }
              }
            }
            """

        let transport = FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(json.utf8)))
        let batch = try await fetchWork(
            GitHubSyncClient(executor: makeExecutor(transport: HydratingTransport(transport))),
            scope: .organization(login: "acme-org"), currentUserLogin: "abraham")

        let writable = try #require(batch.reviewRequestedPRs.first { $0.number == 510 })
        #expect(writable.prHealth?.workflowsAwaitingApprovalCount == 2)

        let readOnly = try #require(batch.reviewRequestedPRs.first { $0.number == 511 })
        #expect(readOnly.prHealth?.workflowsAwaitingApprovalCount == 0)
    }

    @Test(
        "PR latest activity accounts for reviews and commits (not just comments), and Copilot task missing timestamps use the injected clock"
    )
    func prReviewCommitActivityAndInjectedCopilotClock() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_765_030_000)
        let graphqlJSON = """
            {
              "data": {
                "rateLimit": { "cost": 1, "remaining": 4999, "resetAt": "2026-12-06T15:00:00Z" },
                "authoredPRs": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "__typename": "PullRequest",
                      "number": 601,
                      "title": "Reviewed by sara after author comment",
                      "url": "https://github.com/abraham/right-meow/pull/601",
                      "state": "OPEN",
                      "isDraft": false,
                      "updatedAt": "2026-12-06T14:00:00Z",
                      "repository": { "name": "right-meow", "owner": { "login": "abraham" } },
                      "author": { "login": "abraham", "__typename": "User" },
                      "mergeable": "MERGEABLE",
                      "mergeStateStatus": "CLEAN",
                      "reviewDecision": "REVIEW_REQUIRED",
                      "reviewRequests": { "nodes": [] },
                      "commits": {
                        "nodes": [
                          {
                            "commit": {
                              "committedDate": "2026-12-06T12:00:00Z",
                              "author": { "user": { "login": "abraham" } },
                              "statusCheckRollup": null,
                              "checkSuites": { "nodes": [] }
                            }
                          }
                        ]
                      },
                      "reviews": {
                        "nodes": [
                          {
                            "author": { "login": "sara", "__typename": "User" },
                            "submittedAt": "2026-12-06T14:00:00Z",
                            "updatedAt": "2026-12-06T14:00:00Z"
                          }
                        ]
                      },
                      "reviewThreads": { "nodes": [] },
                      "comments": {
                        "nodes": [
                          { "author": { "login": "abraham", "__typename": "User" }, "updatedAt": "2026-12-06T13:00:00Z" }
                        ]
                      }
                    },
                    {
                      "__typename": "PullRequest",
                      "number": 602,
                      "title": "Author pushed commit after sara review",
                      "url": "https://github.com/abraham/right-meow/pull/602",
                      "state": "OPEN",
                      "isDraft": false,
                      "updatedAt": "2026-12-06T15:00:00Z",
                      "repository": { "name": "right-meow", "owner": { "login": "abraham" } },
                      "author": { "login": "abraham", "__typename": "User" },
                      "mergeable": "MERGEABLE",
                      "mergeStateStatus": "CLEAN",
                      "reviewDecision": "REVIEW_REQUIRED",
                      "reviewRequests": { "nodes": [] },
                      "commits": {
                        "nodes": [
                          {
                            "commit": {
                              "committedDate": "2026-12-06T15:00:00Z",
                              "author": { "user": { "login": "abraham" } },
                              "statusCheckRollup": null,
                              "checkSuites": { "nodes": [] }
                            }
                          }
                        ]
                      },
                      "reviews": {
                        "nodes": [
                          {
                            "author": { "login": "sara", "__typename": "User" },
                            "submittedAt": "2026-12-06T14:00:00Z",
                            "updatedAt": "2026-12-06T14:00:00Z"
                          }
                        ]
                      },
                      "reviewThreads": { "nodes": [] },
                      "comments": { "nodes": [] }
                    }
                  ]
                },
                "assignedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "reviewRequestedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "assignedIssues": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "mentionedItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "namespaceItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] }
              }
            }
            """
        let copilotJSON = """
            {
              "tasks": [
                {
                  "id": "no-ts-1",
                  "name": "Timeless Copilot task",
                  "state": "waiting_for_user",
                  "repository": { "full_name": "abraham/right-meow" }
                }
              ]
            }
            """

        let transport = FakeHTTPTransport { request in
            if request.url.path.hasSuffix("/agents/tasks") {
                return HTTPResponse(statusCode: 200, body: Data(copilotJSON.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(graphqlJSON.utf8))
        }
        let client = GitHubSyncClient(
            executor: makeExecutor(transport: HydratingTransport(transport), now: fixedNow), now: { fixedNow })
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")

        let work = try await fetchWork(client, scope: scope, currentUserLogin: "abraham")
        let pr601 = try #require(work.authoredPRs.first { $0.number == 601 })
        let pr602 = try #require(work.authoredPRs.first { $0.number == 602 })

        // Sara's 14:00 review is newer than Abraham's 13:00 comment -> NOT waiting on reply.
        #expect(pr601.lastActivityByCurrentUser == false)
        // Abraham's 15:00 commit is newer than Sara's 14:00 review -> last actor is current user.
        #expect(pr602.lastActivityByCurrentUser == true)

        // Copilot task without updated_at/created_at falls back deterministically to injected `now`.
        guard case .modified(let page, _) = try await client.fetchCopilotTasks(scope: scope, validator: nil) else {
            Issue.record("Expected .modified Copilot tasks")
            return
        }
        let task = try #require(page.items.first)
        #expect(task.updatedAt == fixedNow)
        #expect(task.lastHumanActivityAt == fixedNow)
    }

    @Test(
        "GitHubRequestExecutor short-circuits exhausted resource pools until resetAt without blocking other pools, and GraphQL RATE_LIMITED propagates reset headers"
    )
    func rateLimitCooldownShortCircuitsUntilReset() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = TestClock(start)
        let coreReset = start.addingTimeInterval(120)
        let graphQLReset = start.addingTimeInterval(300)

        let transport = FakeHTTPTransport { request in
            if request.url.path.hasSuffix("/graphql") {
                return HTTPResponse(
                    statusCode: 200,
                    headers: ["X-RateLimit-Reset": String(Int(graphQLReset.timeIntervalSince1970))],
                    body: Data(
                        #"{"data":null,"errors":[{"type":"RATE_LIMITED","message":"API rate limit exceeded"}]}"#.utf8)
                )
            }
            if clock.now() < coreReset {
                return HTTPResponse(
                    statusCode: 403,
                    headers: [
                        "X-RateLimit-Resource": "core",
                        "X-RateLimit-Remaining": "0",
                        "X-RateLimit-Reset": String(Int(coreReset.timeIntervalSince1970)),
                    ],
                    body: Data(#"{"message":"API rate limit exceeded"}"#.utf8)
                )
            }
            return HTTPResponse(statusCode: 200, body: Data("[]".utf8))
        }

        let tracker = RateLimitTracker()
        let executor = GitHubRequestExecutor(
            transport: transport,
            rateLimitTracker: tracker,
            tokenProvider: { "test-oauth-token" },
            sleep: { _ in },
            now: { clock.now() }
        )
        let client = GitHubSyncClient(executor: executor, now: { clock.now() })

        // 1. First REST call hits transport and gets 403 rate limited on `core`.
        await #expect(throws: GitHubAPIError.rateLimited(resource: "core", resetAt: coreReset, isSecondary: false)) {
            _ = try await client.fetchNotifications(validator: nil)
        }
        #expect(await transport.requests.count == 1)

        // 2. Subsequent REST call (`core`) short-circuits without hitting transport.
        await #expect(throws: GitHubAPIError.rateLimited(resource: "core", resetAt: coreReset, isSecondary: false)) {
            _ = try await client.fetchCopilotTasks(scope: .personal(ownerLogin: "abraham"), validator: nil)
        }
        #expect(await transport.requests.count == 1)

        // 3. GraphQL (`graphql` pool) is NOT blocked by `core`, parses X-RateLimit-Reset, and trips its own cooldown.
        await #expect(
            throws: GitHubAPIError.rateLimited(resource: "graphql", resetAt: graphQLReset, isSecondary: false)
        ) {
            _ = try await client.fetchPullRequest(
                owner: "abraham", repo: "right-meow", number: 1, currentUserLogin: "abraham")
        }
        let countAfterGraphQL = await transport.requests.count
        #expect(countAfterGraphQL == 2)

        // 4. Subsequent GraphQL call short-circuits without hitting transport.
        await #expect(
            throws: GitHubAPIError.rateLimited(resource: "graphql", resetAt: graphQLReset, isSecondary: false)
        ) {
            _ = try await client.fetchPullRequest(
                owner: "abraham", repo: "right-meow", number: 2, currentUserLogin: "abraham")
        }
        #expect(await transport.requests.count == countAfterGraphQL)

        // 5. Advancing clock to coreReset expires `core` cooldown while `graphql` stays cooled down.
        clock.advance(by: 120)
        if case .modified(let page, _) = try await client.fetchNotifications(validator: nil) {
            #expect(page.items.isEmpty)
        } else {
            Issue.record("Expected .modified once core rate-limit window elapsed")
        }
        #expect(await transport.requests.count == countAfterGraphQL + 1)
    }

    @Test(
        "Read retries apply jitter, honor bounded Retry-After on 503, filter to transient URLErrors, preserve errorCode, and use an ephemeral URLSession"
    )
    func hardenedReadRetriesAndEphemeralSession() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let url = URL(string: "https://api.github.com/notifications")!

        actor SleepRecorder {
            private(set) var delays: [TimeInterval] = []
            func record(_ delay: TimeInterval) { delays.append(delay) }
        }

        // 1. Jittered backoff + 503 Retry-After (within 30s cap).
        let sleeps1 = SleepRecorder()
        let retryTransport = FakeHTTPTransport(responses: [
            HTTPResponse(statusCode: 502),
            HTTPResponse(statusCode: 503, headers: ["Retry-After": "4"]),
            HTTPResponse(statusCode: 200, body: Data("[]".utf8)),
        ])
        let retryExecutor = GitHubRequestExecutor(
            transport: retryTransport,
            tokenProvider: { "test-oauth-token" },
            sleep: { await sleeps1.record($0) },
            now: { now },
            jitterFactor: { 0.25 }
        )
        let ok = try await retryExecutor.execute(
            method: "GET", url: url, operation: "GET /notifications", isIdempotentRead: true)
        #expect(ok.statusCode == 200)
        #expect(await retryTransport.requests.count == 3)
        #expect(await sleeps1.delays == [0.625, 5.0])

        // 2. 503 with Retry-After > maxRetryAfterSleepSeconds fails fast without blocking.
        let sleeps2 = SleepRecorder()
        let longRetryTransport = FakeHTTPTransport(responses: [
            HTTPResponse(statusCode: 503, headers: ["Retry-After": "120"]),
            HTTPResponse(statusCode: 200, body: Data("[]".utf8)),
        ])
        let longRetryExecutor = GitHubRequestExecutor(
            transport: longRetryTransport,
            tokenProvider: { "test-oauth-token" },
            sleep: { await sleeps2.record($0) },
            now: { now },
            jitterFactor: { 0 }
        )
        await #expect(throws: GitHubAPIError.serverError(statusCode: 503, message: "HTTP 503")) {
            _ = try await longRetryExecutor.execute(
                method: "GET", url: url, operation: "GET /notifications", isIdempotentRead: true)
        }
        #expect(await longRetryTransport.requests.count == 1)
        #expect(await sleeps2.delays.isEmpty)

        // 3. Transient URLError(.timedOut) retries up to 3 attempts and preserves URLError.errorCode.
        let sleeps3 = SleepRecorder()
        let timedOutError = URLError(.timedOut)
        let transientTransport = FakeHTTPTransport(results: [
            .failure(timedOutError),
            .failure(timedOutError),
            .failure(timedOutError),
        ])
        let transientExecutor = GitHubRequestExecutor(
            transport: transientTransport,
            tokenProvider: { "test-oauth-token" },
            sleep: { await sleeps3.record($0) },
            now: { now },
            jitterFactor: { 0 }
        )
        do {
            _ = try await transientExecutor.execute(
                method: "GET", url: url, operation: "GET /notifications", isIdempotentRead: true)
            Issue.record("Expected GitHubAPIError.network for repeated .timedOut")
        } catch GitHubAPIError.network(let code, _) {
            #expect(code == URLError.timedOut.rawValue)
        }
        #expect(await transientTransport.requests.count == 3)
        #expect(await sleeps3.delays == [0.5, 1.5])

        // 4. Non-transient URLError(.secureConnectionFailed) never retries and preserves errorCode.
        let sleeps4 = SleepRecorder()
        let tlsError = URLError(.secureConnectionFailed)
        let tlsTransport = FakeHTTPTransport(results: [
            .failure(tlsError),
            .success(HTTPResponse(statusCode: 200)),
        ])
        let tlsExecutor = GitHubRequestExecutor(
            transport: tlsTransport,
            tokenProvider: { "test-oauth-token" },
            sleep: { await sleeps4.record($0) },
            now: { now },
            jitterFactor: { 0 }
        )
        do {
            _ = try await tlsExecutor.execute(
                method: "GET", url: url, operation: "GET /notifications", isIdempotentRead: true)
            Issue.record("Expected GitHubAPIError.network for TLS error")
        } catch GitHubAPIError.network(let code, _) {
            #expect(code == URLError.secureConnectionFailed.rawValue)
        }
        #expect(await tlsTransport.requests.count == 1)
        #expect(await sleeps4.delays.isEmpty)

        // 5. URLError(.cancelled) maps to CancellationError with zero retries.
        let cancelTransport = FakeHTTPTransport(results: [.failure(URLError(.cancelled))])
        let cancelExecutor = GitHubRequestExecutor(
            transport: cancelTransport,
            tokenProvider: { "test-oauth-token" },
            sleep: { _ in },
            now: { now },
            jitterFactor: { 0 }
        )
        await #expect(throws: CancellationError.self) {
            _ = try await cancelExecutor.execute(
                method: "GET", url: url, operation: "GET /notifications", isIdempotentRead: true)
        }
        #expect(await cancelTransport.requests.count == 1)

        // 6. Default REST/GraphQL URLSession configuration is ephemeral with no cache/cookies and 20s request timeout.
        let config = URLSessionHTTPTransport.makeDefaultSessionConfiguration()
        #expect(config.timeoutIntervalForRequest == 20)
        #expect(config.timeoutIntervalForResource == 60)
        #expect(config.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(config.httpShouldSetCookies == false)
        #expect(config.httpCookieStorage == nil)
        #expect(config.urlCache == nil)
    }

    @Test("GitHubRequestExecutor parses organization name and authorizationURL from X-GitHub-SSO")
    func parsesSSOOrganizationFromHeader() async {
        let ssoURL = URL(string: "https://github.com/orgs/acme-corp/sso?authorization_request=req-42")!
        let transport = FakeHTTPTransport(
            response: HTTPResponse(
                statusCode: 403,
                headers: ["X-GitHub-SSO": "required; url=\(ssoURL.absoluteString)"],
                body: Data(#"{"message":"Resource protected by organization SAML enforcement."}"#.utf8)
            )
        )
        let executor = makeExecutor(transport: transport)
        await #expect(
            throws: GitHubAPIError.ssoRequired(organization: "acme-corp", authorizationURL: ssoURL)
        ) {
            _ = try await executor.execute(
                method: "GET",
                url: URL(string: "https://api.github.com/notifications")!,
                operation: "GET /notifications",
                isIdempotentRead: true
            )
        }
    }

    @Test("Work searches omit mergeStateStatus and resolve it only for merge-ready PRs in a follow-up query")
    func mergeStateResolvedOnlyForMergeReadyCandidates() async throws {
        func pullRequest(id: String, number: Int, reviewDecision: String) -> String {
            """
            {
              "__typename": "PullRequest", "id": "\(id)", "number": \(number), "title": "PR \(number)",
              "url": "https://github.com/acme/api/pull/\(number)", "state": "OPEN", "isDraft": false,
              "updatedAt": "2026-12-06T14:00:00Z",
              "repository": { "name": "api", "owner": { "login": "acme" } },
              "author": { "login": "abraham", "__typename": "User" },
              "mergeable": "MERGEABLE", "reviewDecision": "\(reviewDecision)",
              "commits": { "nodes": [{ "commit": { "statusCheckRollup": { "state": "SUCCESS" } } }] }
            }
            """
        }
        let authoredNodes = [
            pullRequest(id: "PR_ready", number: 501, reviewDecision: "APPROVED"),
            pullRequest(id: "PR_unreviewed", number: 502, reviewDecision: "REVIEW_REQUIRED"),
        ].joined(separator: ",")
        let transport = FakeHTTPTransport { request in
            let query = String(decoding: request.body ?? Data(), as: UTF8.self)
            if query.contains("PullRequestMergeStates") {
                let body = #"{"data": {"nodes": [{"id": "PR_ready", "mergeStateStatus": "CLEAN"}]}}"#
                return HTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
            let nodes = query.contains("authoredPRs: search") ? authoredNodes : ""
            let alias =
                ["authoredPRs", "assignedPRs", "reviewRequestedPRs", "assignedIssues", "mentionedItems"]
                .first { query.contains("\($0): search") } ?? "authoredPRs"
            let body = """
                {"data": {"\(alias)": {"pageInfo": {"hasNextPage": false, "endCursor": null}, "nodes": [\(nodes)]}}}
                """
            return HTTPResponse(statusCode: 200, body: Data(body.utf8))
        }
        let client = GitHubSyncClient(executor: makeExecutor(transport: HydratingTransport(transport)))

        let batch = try await fetchWork(
            client,
            scope: .organization(login: "acme"), currentUserLogin: "abraham")

        let states = Dictionary(
            uniqueKeysWithValues: batch.authoredPRs.map { ($0.number, $0.prHealth?.mergeableState) })
        #expect(states[501] == .known(.clean))
        #expect(states[502] == .unknown(reason: "merge_state_unresolved"))

        let queries = await transport.requests.map { String(decoding: $0.body ?? Data(), as: UTF8.self) }
        let mergeStateQueries = queries.filter { $0.contains("PullRequestMergeStates") }
        #expect(mergeStateQueries.count == 1)
        #expect(mergeStateQueries.allSatisfy { $0.contains("PR_ready") && !$0.contains("PR_unreviewed") })
        #expect(
            queries.filter { !$0.contains("PullRequestMergeStates") }.allSatisfy { !$0.contains("mergeStateStatus") })
    }

    @Test("GraphQL traces report returned node count and query cost for the Activity Log")
    func graphQLTraceReportsNodeCountAndCost() async throws {
        actor Traces {
            var events: [APITraceEvent] = []
            func record(_ event: APITraceEvent) { events.append(event) }
        }
        let traces = Traces()
        let body = """
            {"data": {"rateLimit": {"cost": 2, "remaining": 4990, "resetAt": "2026-12-06T15:00:00Z"},
              "authoredPRs": {"pageInfo": {"hasNextPage": false, "endCursor": null}, "nodes": []},
              "nodes": [{"id": "PR_1"}, null, {"id": "PR_2"}]}}
            """
        let executor = GitHubRequestExecutor(
            transport: FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(body.utf8))),
            tokenProvider: { "test-oauth-token" },
            traceHandler: { await traces.record($0) },
            sleep: { _ in }
        )

        _ = try await executor.execute(
            method: "POST",
            url: URL(string: "https://api.github.com/graphql")!,
            operation: "GraphQL Example",
            body: Data("{}".utf8),
            isIdempotentRead: true
        )
        _ = try await executor.execute(
            method: "GET",
            url: URL(string: "https://api.github.com/notifications")!,
            operation: "GET /notifications",
            isIdempotentRead: true
        )

        #expect(await traces.events.map(\.detail) == ["2 nodes, cost 2", nil])
    }
}

// MARK: - Discover → hydrate over search fixtures

/// Runs the production sync path (`discoverWork`, then `hydrateWork` with every tier) and groups the hydrated items by
/// slice with that slice's membership sources, as the node cache composes them on read. A search that failed reports
/// its slice as truncated, since its cached membership is kept.
private func fetchWork(
    _ client: GitHubSyncClient,
    scope: WorkspaceScope,
    currentUserLogin: String
) async throws -> WorkspaceWorkBatch {
    let discovery = try await client.discoverWork(scope: scope, currentUserLogin: currentUserLogin)
    var slicesByID: [TaskCanonicalID: Set<WorkSearchSlice>] = [:]
    var nodes: [TaskCanonicalID: DiscoveredWorkNode] = [:]
    for (slice, sliceNodes) in discovery.nodesBySlice {
        for node in sliceNodes {
            slicesByID[node.canonicalID, default: []].insert(slice)
            nodes[node.canonicalID] = node
        }
    }
    let requests = nodes.values.sorted { $0.canonicalID < $1.canonicalID }.map { node in
        WorkHydrationRequest(
            canonicalID: node.canonicalID,
            nodeID: node.nodeID,
            kind: node.kind,
            slices: slicesByID[node.canonicalID] ?? [],
            tiers: [.content, .volatile, .slowMetadata]
        )
    }
    let collected = HydratedItems()
    let hydration = try await client.hydrateWork(requests, currentUserLogin: currentUserLogin) { batch in
        await collected.add(batch.items)
    }
    let items = await collected.items

    func slice(_ slice: WorkSearchSlice) -> [TaskItem] {
        (discovery.nodesBySlice[slice] ?? []).compactMap { node in
            items[node.canonicalID].map { $0.withSources(node.sources) }
        }
    }
    var slices: [WorkSearchSlice] = [.authoredPR, .assignedPR, .reviewRequested, .assignedIssue, .mention]
    if case .personal = scope {
        slices.append(.ownedRepo)
    }
    return WorkspaceWorkBatch(
        authoredPRs: slice(.authoredPR),
        assignedPRs: slice(.assignedPR),
        reviewRequestedPRs: slice(.reviewRequested),
        assignedIssues: slice(.assignedIssue),
        mentionedItems: slice(.mention),
        namespaceItems: slice(.ownedRepo),
        isTruncatedBySource: Dictionary(
            uniqueKeysWithValues: slices.map { slice in
                (slice, discovery.nodesBySlice[slice] == nil ? true : discovery.isTruncatedBySlice[slice] ?? false)
            }),
        partialErrors: discovery.partialErrors + hydration.partialErrors
    )
}

private actor HydratedItems {
    private(set) var items: [TaskCanonicalID: TaskItem] = [:]

    func add(_ batch: [TaskItem]) {
        for item in batch {
            items[item.canonicalID] = item
        }
    }
}

/// Lets search fixtures (which return every field) drive discover → hydrate: discovery responses pass through with a
/// deterministic `id` added to nodes that lack one, and `WorkHydration` / `ReviewRequestSources` `nodes(ids:)` requests
/// are answered with those full nodes. Every other request (including `PullRequestMergeStates`) reaches the wrapped transport.
private actor HydratingTransport: HTTPTransport {
    private let inner: any HTTPTransport
    private var nodesByID: [String: [String: Any]] = [:]
    private(set) var hydrationQueries: [String] = []

    init(_ inner: any HTTPTransport) {
        self.inner = inner
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let query =
            ((try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any])?["query"] as? String
            ?? ""
        if query.contains("query WorkHydration") || query.contains("query ReviewRequestSources") {
            if query.contains("query WorkHydration") {
                hydrationQueries.append(query)
            }
            let nodes = Self.requestedIDs(in: query).compactMap { nodesByID[$0] }
            let body = try JSONSerialization.data(withJSONObject: ["data": ["nodes": nodes]])
            return HTTPResponse(statusCode: 200, body: body)
        }
        let response = try await inner.send(request)
        guard query.contains("query WorkspaceDiscovery"), response.statusCode == 200,
            var object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any],
            var data = object["data"] as? [String: Any]
        else { return response }
        for (alias, value) in data {
            guard var connection = value as? [String: Any], let nodes = connection["nodes"] as? [Any] else { continue }
            connection["nodes"] = nodes.map { entry -> Any in
                guard var node = entry as? [String: Any] else { return entry }
                if node["id"] == nil, let id = Self.syntheticID(for: node) {
                    node["id"] = id
                }
                if let id = node["id"] as? String {
                    nodesByID[id] = node
                }
                return node
            }
            data[alias] = connection
        }
        object["data"] = data
        return HTTPResponse(
            statusCode: response.statusCode,
            headers: response.headers,
            body: try JSONSerialization.data(withJSONObject: object)
        )
    }

    private static func syntheticID(for node: [String: Any]) -> String? {
        guard let number = node["number"] as? Int,
            let repository = node["repository"] as? [String: Any],
            let name = repository["name"] as? String,
            let owner = (repository["owner"] as? [String: Any])?["login"] as? String
        else { return nil }
        let raw = "\(node["__typename"] as? String ?? "Node")_\(owner)_\(name)_\(number)"
        return String(raw.map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "-" })
    }

    private static func requestedIDs(in query: String) -> [String] {
        guard let open = query.range(of: "nodes(ids: ["),
            let close = query.range(of: "]", range: open.upperBound..<query.endIndex)
        else { return [] }
        return query[open.upperBound..<close.lowerBound].split(separator: ",")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) }
    }
}

extension TaskItem {
    fileprivate func withSources(_ sources: Set<TaskSource>) -> TaskItem {
        TaskItem(
            canonicalID: canonicalID,
            repoOwner: repoOwner,
            repoName: repoName,
            kind: kind,
            number: number,
            title: title,
            url: url,
            authorLogin: authorLogin,
            authorAvatarURL: authorAvatarURL,
            isAuthorBot: isAuthorBot,
            sources: sources,
            isOpen: isOpen,
            updatedAt: updatedAt,
            lastHumanActivityAt: lastHumanActivityAt,
            lastActivityByCurrentUser: lastActivityByCurrentUser,
            prHealth: prHealth,
            issueMetadata: issueMetadata,
            workflow: workflow,
            copilotState: copilotState,
            linkedPRNumber: linkedPRNumber,
            notificationThreadID: notificationThreadID,
            snoozeExpiredAt: snoozeExpiredAt
        )
    }
}
