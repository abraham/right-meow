import Domain
import Foundation
import GitHubAPI
import TestSupport
import Testing

@Suite("GitHub Event Streams & Single-PR Refetch Tests")
struct GitHubEventStreamTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_765_100_000)

    private func makeExecutor(
        transport: any HTTPTransport = FakeHTTPTransport(),
        streamingTransport: (any HTTPStreamingTransport)? = nil,
        baseURL: URL = URL(string: "https://api.github.com")!,
        now: Date? = nil
    ) -> GitHubRequestExecutor {
        let resolvedNow = now ?? fixedNow
        return GitHubRequestExecutor(
            transport: transport,
            streamingTransport: streamingTransport,
            tokenProvider: { "test-oauth-token" },
            apiBaseURL: baseURL,
            sleep: { _ in },
            now: { resolvedNow }
        )
    }

    // MARK: - SSEFrameParser

    @Test("SSEFrameParser handles CRLF/CR/LF across chunk boundaries, BOM, comments, IDs, and multi-line data")
    func sseParserFramingRules() throws {
        var parser = SSEFrameParser()
        // UTF-8 BOM + comment heartbeat + CRLF split across chunks + multi-line data + ID carry-over + NUL ID ignored.
        let chunk1 = Data([0xEF, 0xBB, 0xBF]) + Data(": keep-alive\r".utf8)
        let chunk2 = Data("\nid: evt-1\nevent: custom.type\ndata: line 1\ndata: line 2\n\n".utf8)
        let chunk3 = Data("id: bad\0id\ndata: carries id\r\r".utf8)
        // Event with no data resets event type before next frame.
        let chunk4 = Data("event: stale\n\ndata: defaults to message\n\n".utf8)
        // Unterminated trailing frame is discarded on finish().
        let chunk5 = Data("data: partial trailing".utf8)

        var items: [SSEStreamItem] = []
        items.append(contentsOf: try parser.feed(chunk1))
        items.append(contentsOf: try parser.feed(chunk2))
        items.append(contentsOf: try parser.feed(chunk3))
        items.append(contentsOf: try parser.feed(chunk4))
        items.append(contentsOf: try parser.feed(chunk5))
        parser.finish()

        #expect(
            items == [
                .comment("keep-alive"),
                .frame(SSEFrame(id: "evt-1", event: "custom.type", data: "line 1\nline 2")),
                .frame(SSEFrame(id: "evt-1", event: "message", data: "carries id")),
                .frame(SSEFrame(id: "evt-1", event: "message", data: "defaults to message")),
            ]
        )
    }

    @Test("SSEFrameParser preserves multi-byte UTF-8 split across chunks and enforces maxLineBytes")
    func sseParserUTF8AndLineCap() throws {
        var parser = SSEFrameParser(maxLineBytes: 32)
        let full = Data("data: hello 🐱\n\n".utf8)
        let splitIndex = 13  // Splits inside the 4-byte cat emoji
        let first = try parser.feed(full.prefix(splitIndex))
        let second = try parser.feed(full.dropFirst(splitIndex))

        #expect(first.isEmpty)
        #expect(second == [.frame(SSEFrame(id: "", event: "message", data: "hello 🐱"))])

        var capped = SSEFrameParser(maxLineBytes: 8)
        #expect(throws: SSEParserError.lineTooLong(maxBytes: 8)) {
            _ = try capped.feed(Data("data: 123456789\n\n".utf8))
        }
    }

    // MARK: - Availability & Subscription CRUD

    @Test("checkAvailability handles 200, 403 not_enabled, 404, and unsupported hosts without network on GHES")
    func checkAvailabilityMatrix() async throws {
        // 1. Unsupported host makes zero requests.
        let ghesTransport = FakeHTTPTransport()
        let ghesClient = GitHubEventStreamClient(
            executor: makeExecutor(
                transport: ghesTransport,
                baseURL: URL(string: "https://github.enterprise.internal/api/v3")!
            )
        )
        #expect(try await ghesClient.checkAvailability() == .unsupportedHost)
        #expect(await ghesTransport.requests.isEmpty)

        // 2. 200 OK -> .available
        let okTransport = FakeHTTPTransport(
            response: HTTPResponse(statusCode: 200, body: Data(#"{"subscriptions":[]}"#.utf8))
        )
        let okClient = GitHubEventStreamClient(executor: makeExecutor(transport: okTransport))
        #expect(try await okClient.checkAvailability() == .available)
        let probeRequest = try #require(await okTransport.requests.first)
        #expect(probeRequest.url.absoluteString == "https://api.github.com/event-subscriptions?per_page=1")

        // 3. 403 EventSubscription/not_enabled -> .previewNotEnabled
        let previewErrorJSON = #"""
            {
              "message": "Forbidden",
              "errors": [{ "resource": "EventSubscription", "code": "not_enabled" }]
            }
            """#
        let previewTransport = FakeHTTPTransport(
            response: HTTPResponse(statusCode: 403, body: Data(previewErrorJSON.utf8))
        )
        let previewClient = GitHubEventStreamClient(executor: makeExecutor(transport: previewTransport))
        #expect(try await previewClient.checkAvailability() == .previewNotEnabled)

        // 4. 404 -> .unsupportedHost
        let notFoundTransport = FakeHTTPTransport(response: HTTPResponse(statusCode: 404))
        let notFoundClient = GitHubEventStreamClient(executor: makeExecutor(transport: notFoundTransport))
        #expect(try await notFoundClient.checkAvailability() == .unsupportedHost)
    }

    @Test("createSubscription deduplicates types, distinguishes 201 vs 200, and maps 422 limit and 503 Retry-After")
    func createSubscriptionLifecycleAndErrors() async throws {
        let subJSON = #"""
            {
              "id": "sub_123",
              "resource_url": "https://github.com/abraham/right-meow/pull/42",
              "event_types": [
                "com.github.pull_request.review.submitted.v1",
                "com.github.pull_request.state.changed.v1"
              ],
              "created_at": "2026-12-08T10:00:00Z",
              "expires_at": "2026-12-09T10:00:00Z",
              "url": "https://api.github.com/event-subscriptions/sub_123",
              "events_url": "https://api.github.com/event-subscriptions/sub_123/events"
            }
            """#
        let limitJSON = #"{"message":"Subscription limit exceeded"}"#
        let invalidJSON = #"""
            {
              "message": "Validation Failed",
              "errors": [{ "resource": "EventSubscription", "field": "event_types", "code": "invalid", "message": "unknown event type" }]
            }
            """#
        let transport = FakeHTTPTransport(responses: [
            HTTPResponse(statusCode: 201, body: Data(subJSON.utf8)),
            HTTPResponse(statusCode: 200, body: Data(subJSON.utf8)),
            HTTPResponse(statusCode: 422, body: Data(limitJSON.utf8)),
            HTTPResponse(statusCode: 422, body: Data(invalidJSON.utf8)),
            HTTPResponse(
                statusCode: 503,
                headers: ["Retry-After": "12"],
                body: Data(#"{"message":"Service Unavailable"}"#.utf8)
            ),
        ])
        let client = GitHubEventStreamClient(executor: makeExecutor(transport: transport))
        let prURL = URL(string: "https://github.com/abraham/right-meow/pull/42")!

        let created = try await client.createSubscription(
            resourceURL: prURL,
            eventTypes: [.pullRequestReviewSubmitted, .pullRequestReviewSubmitted, .pullRequestStateChanged]
        )
        #expect(created.wasCreated)
        #expect(created.subscription.id == "sub_123")
        #expect(created.subscription.eventTypes == [.pullRequestReviewSubmitted, .pullRequestStateChanged])

        let firstBody = try #require(await transport.requests.first?.body)
        let firstPayload = try #require(JSONSerialization.jsonObject(with: firstBody) as? [String: Any])
        #expect(
            firstPayload["event_types"] as? [String] == [
                "com.github.pull_request.review.submitted.v1",
                "com.github.pull_request.state.changed.v1",
            ]
        )

        let reused = try await client.createSubscription(
            resourceURL: prURL,
            eventTypes: [.pullRequestReviewSubmitted, .pullRequestStateChanged]
        )
        #expect(!reused.wasCreated)

        await #expect(throws: GitHubEventStreamError.subscriptionLimitReached(message: "Subscription limit exceeded")) {
            _ = try await client.createSubscription(resourceURL: prURL, eventTypes: [.pullRequestStateChanged])
        }

        await #expect(
            throws: GitHubEventStreamError.invalidSubscriptionRequest(
                message: "Validation Failed",
                details: ["unknown event type"]
            )
        ) {
            _ = try await client.createSubscription(resourceURL: prURL, eventTypes: [.unknown("bad.type")])
        }

        await #expect(
            throws: GitHubEventStreamError.retryableServerError(
                statusCode: 503,
                retryAfterSeconds: 12,
                message: "Service Unavailable"
            )
        ) {
            _ = try await client.createSubscription(resourceURL: prURL, eventTypes: [.pullRequestStateChanged])
        }
    }

    @Test("listSubscriptions follows Link pagination up to limit and deleteSubscription maps 404")
    func listAndDeleteSubscriptions() async throws {
        let page1 = #"""
            {
              "subscriptions": [
                {
                  "id": "sub_1",
                  "resource_url": "https://github.com/abraham/right-meow/pull/1",
                  "event_types": ["com.github.pull_request.state.changed.v1"],
                  "created_at": "2026-12-08T10:00:00Z",
                  "expires_at": "2026-12-09T10:00:00Z"
                }
              ]
            }
            """#
        let page2 = #"""
            {
              "subscriptions": [
                {
                  "id": "sub_2",
                  "resource_url": "https://github.com/abraham/right-meow/pull/2",
                  "event_types": ["com.github.pull_request.head.changed.v1"],
                  "created_at": "2026-12-08T09:00:00Z",
                  "expires_at": "2026-12-09T09:00:00Z"
                },
                {
                  "id": "sub_3",
                  "resource_url": "https://github.com/abraham/right-meow/pull/3",
                  "event_types": ["com.github.pull_request.head.changed.v1"],
                  "created_at": "2026-12-08T08:00:00Z",
                  "expires_at": "2026-12-09T08:00:00Z"
                }
              ]
            }
            """#
        let transport = FakeHTTPTransport(responses: [
            HTTPResponse(
                statusCode: 200,
                headers: ["Link": #"<https://api.github.com/event-subscriptions?page=2>; rel="next""#],
                body: Data(page1.utf8)
            ),
            HTTPResponse(statusCode: 200, body: Data(page2.utf8)),
            HTTPResponse(statusCode: 204),
            HTTPResponse(statusCode: 404, body: Data(#"{"message":"Not Found"}"#.utf8)),
        ])
        let client = GitHubEventStreamClient(executor: makeExecutor(transport: transport))

        let subs = try await client.listSubscriptions(limit: 2)
        #expect(subs.map(\.id) == ["sub_1", "sub_2"])

        try await client.deleteSubscription(id: "sub_1")
        await #expect(throws: GitHubEventStreamError.subscriptionNotFound(id: "sub_gone")) {
            try await client.deleteSubscription(id: "sub_gone")
        }
    }

    // MARK: - SSE Event Stream Consumption

    @Test("openEventStream streams heartbeats, CloudEvents, skips malformed JSON, and stops on github.stream.end")
    func openEventStreamEndToEnd() async throws {
        let streamingTransport = FakeHTTPStreamingTransport(responses: [
            FakeHTTPStreamingTransport.makeTextResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream; charset=utf-8"],
                chunks: [
                    ": heartbeat\n",
                    "id: e1\nevent: com.github.pull_request.check_suite.status.changed.v1\n"
                        + #"data: {"id":"e1","type":"com.github.pull_request.check_suite.status.changed.v1","time":"2026-12-08T10:05:00Z","data":{"api_url":"https://api.github.com/repos/abraham/right-meow/check-suites/99","conclusion":"failure"}}"#
                        + "\n\n",
                    "id: e2\nevent: com.github.pull_request.future.v1\n"
                        + "data: not-valid-json\n\n",
                    "id: e3\nevent: com.github.pull_request.future.v1\n"
                        + #"data: {"id":"e3","type":"com.github.pull_request.future.v1","data":{"api_url":"https://api.github.com/repos/abraham/right-meow/pulls/42"}}"#
                        + "\n\n",
                    "event: github.stream.end\n"
                        + #"data: {"outcome":"reconnect","reason":"connection_max_age"}"#
                        + "\n\n",
                    "id: e4\ndata: {\"id\":\"e4\"}\n\n",
                ]
            )
        ])
        let client = GitHubEventStreamClient(
            executor: makeExecutor(streamingTransport: streamingTransport)
        )

        let stream = try await client.openEventStream(subscriptionID: "sub_123")
        var messages: [GitHubStreamMessage] = []
        for try await message in stream {
            messages.append(message)
        }

        let request = try #require(await streamingTransport.requests.first)
        #expect(request.headers["Accept"] == "text/event-stream")
        #expect(request.url.absoluteString == "https://api.github.com/event-subscriptions/sub_123/events")

        #expect(messages.count == 4)
        #expect(messages[0] == .heartbeat)
        if case .event(let firstEvent) = messages[1] {
            #expect(firstEvent.id == "e1")
            #expect(firstEvent.type == .pullRequestCheckSuiteStatusChanged)
            #expect(firstEvent.conclusion == "failure")
            #expect(
                firstEvent.apiURL?.absoluteString
                    == "https://api.github.com/repos/abraham/right-meow/check-suites/99"
            )
        } else {
            Issue.record("Expected check suite CloudEvent at index 1")
        }
        if case .event(let futureEvent) = messages[2] {
            #expect(futureEvent.id == "e3")
            #expect(futureEvent.type == .unknown("com.github.pull_request.future.v1"))
        } else {
            Issue.record("Expected unknown future CloudEvent at index 2")
        }
        #expect(messages[3] == .streamEnd(GitHubStreamEnd(outcome: "reconnect", reason: "connection_max_age")))
    }

    @Test("openEventStream rejects unexpected Content-Type and maps 404/401 error responses")
    func openEventStreamErrors() async throws {
        let streamingTransport = FakeHTTPStreamingTransport(responses: [
            FakeHTTPStreamingTransport.makeTextResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                chunks: [#"{}"#]
            ),
            FakeHTTPStreamingTransport.makeTextResponse(
                statusCode: 404,
                headers: ["Content-Type": "application/json"],
                chunks: [#"{"message":"Not Found"}"#]
            ),
            FakeHTTPStreamingTransport.makeTextResponse(
                statusCode: 401,
                headers: ["Content-Type": "application/json"],
                chunks: [#"{"message":"Bad credentials"}"#]
            ),
        ])
        let client = GitHubEventStreamClient(
            executor: makeExecutor(streamingTransport: streamingTransport)
        )

        await #expect(throws: GitHubEventStreamError.unexpectedContentType("application/json")) {
            _ = try await client.openEventStream(subscriptionID: "sub_bad_type")
        }
        await #expect(throws: GitHubEventStreamError.subscriptionNotFound(id: "sub_missing")) {
            _ = try await client.openEventStream(subscriptionID: "sub_missing")
        }
        await #expect(throws: GitHubAPIError.unauthorized(message: "Bad credentials")) {
            _ = try await client.openEventStream(subscriptionID: "sub_auth")
        }
    }

    // MARK: - Single-PR GraphQL Refetch

    @Test("fetchPullRequest refetches PR health and closed/merged state and respects read:project scope")
    func fetchPullRequestSingleRefetch() async throws {
        let json = #"""
            {
              "data": {
                "rateLimit": { "cost": 1, "remaining": 4999, "resetAt": "2026-12-08T12:00:00Z" },
                "repository": {
                  "pullRequest": {
                    "__typename": "PullRequest",
                    "number": 42,
                    "title": "Stream PR events live",
                    "url": "https://github.com/abraham/right-meow/pull/42",
                    "state": "MERGED",
                    "isDraft": false,
                    "updatedAt": "2026-12-08T11:00:00Z",
                    "additions": 210,
                    "deletions": 14,
                    "repository": { "name": "right-meow", "isArchived": false, "owner": { "login": "abraham" } },
                    "author": { "login": "abraham", "__typename": "User" },
                    "mergeable": "MERGEABLE",
                    "mergeStateStatus": "CLEAN",
                    "reviewDecision": "APPROVED",
                    "reviewRequests": { "nodes": [] },
                    "commits": {
                      "nodes": [
                        {
                          "commit": {
                            "statusCheckRollup": { "state": "SUCCESS", "contexts": { "nodes": [] } },
                            "checkSuites": { "nodes": [] }
                          }
                        }
                      ]
                    },
                    "reviews": { "nodes": [] },
                    "reviewThreads": { "nodes": [] },
                    "labels": { "nodes": [{ "name": "enhancement" }] },
                    "comments": { "nodes": [] }
                  }
                }
              }
            }
            """#

        let transportWithoutProject = FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(json.utf8)))
        let tracker = RateLimitTracker()
        let syncWithoutProject = GitHubSyncClient(
            executor: GitHubRequestExecutor(
                transport: transportWithoutProject,
                rateLimitTracker: tracker,
                tokenProvider: { "token" },
                sleep: { _ in },
                now: { fixedNow }
            ),
            grantedScopes: { ["repo", "notifications"] }
        )

        let item = try #require(
            await syncWithoutProject.fetchPullRequest(
                owner: "abraham",
                repo: "right-meow",
                number: 42,
                currentUserLogin: "abraham"
            )
        )
        #expect(item.canonicalID == TaskCanonicalID("pr:abraham/right-meow#42"))
        #expect(!item.isOpen)
        #expect(item.prHealth?.reviewDecision == .known(.approved))
        #expect(item.prHealth?.checksState == .known(.passing))
        #expect(item.sources.isEmpty)

        let queryWithoutProject = try #require(
            await transportWithoutProject.requests.first?.body.flatMap { String(data: $0, encoding: .utf8) }
        )
        #expect(!queryWithoutProject.contains("projectItems"))
        #expect(await tracker.snapshot(for: "graphql")?.remaining == 4999)

        let transportWithProject = FakeHTTPTransport(response: HTTPResponse(statusCode: 200, body: Data(json.utf8)))
        let syncWithProject = GitHubSyncClient(
            executor: makeExecutor(transport: transportWithProject),
            grantedScopes: { ["repo", "read:project"] }
        )
        _ = try await syncWithProject.fetchPullRequest(
            owner: "abraham",
            repo: "right-meow",
            number: 42,
            currentUserLogin: "abraham"
        )
        let queryWithProject = try #require(
            await transportWithProject.requests.first?.body.flatMap { String(data: $0, encoding: .utf8) }
        )
        #expect(queryWithProject.contains("projectItems"))
    }

    @Test("SSEFrameParser enforces maxFrameBytes across multiple data lines and resets between frames")
    func sseParserEnforcesMaxFrameBytes() throws {
        var parser = SSEFrameParser(maxLineBytes: 64, maxFrameBytes: 20)

        // Two consecutive 10-byte frames stay within the 20-byte per-frame cap because budget resets on dispatch.
        let okChunk = Data("data: 1234567890\n\ndata: abcdefghij\n\n".utf8)
        let okItems = try parser.feed(okChunk)
        #expect(
            okItems == [
                .frame(SSEFrame(data: "1234567890")),
                .frame(SSEFrame(data: "abcdefghij")),
            ]
        )

        // Three 10-byte data lines in one frame (32 bytes with '\n' joiners) exceed maxFrameBytes (20).
        let oversizedFrame = Data("data: 1234567890\ndata: 1234567890\ndata: 1234567890\n\n".utf8)
        #expect(throws: SSEParserError.frameTooLarge(maxBytes: 20)) {
            _ = try parser.feed(oversizedFrame)
        }
    }

    @Test("openEventStream cancels the underlying HTTP stream response on unexpected Content-Type")
    func openEventStreamCancelsOnUnexpectedContentType() async throws {
        final class CancelBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _cancelled = false
            var cancelled: Bool { lock.withLock { _cancelled } }
            func markCancelled() { lock.withLock { _cancelled = true } }
        }
        let cancelBox = CancelBox()

        let streamingTransport = FakeHTTPStreamingTransport(responses: [
            FakeHTTPStreamingTransport.makeTextResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                chunks: [#"{"unexpected":true}"#],
                onCancel: { cancelBox.markCancelled() }
            )
        ])
        let client = GitHubEventStreamClient(
            executor: makeExecutor(streamingTransport: streamingTransport)
        )

        await #expect(throws: GitHubEventStreamError.unexpectedContentType("application/json")) {
            _ = try await client.openEventStream(subscriptionID: "sub_bad_ct")
        }
        #expect(cancelBox.cancelled)
    }
}
