import Domain
import Foundation
import GitHubAPI
import TestSupport
import Testing

@Suite("GitHubActionClient Tests")
struct GitHubActionClientTests {
    private func makeClient(transport: any HTTPTransport) -> GitHubActionClient {
        let executor = GitHubRequestExecutor(
            transport: transport,
            tokenProvider: { "test-oauth-token" },
            sleep: { _ in }
        )
        return GitHubActionClient(executor: executor)
    }

    @Test(
        "All v1 REST write actions serialize exact paths, methods, and JSON payloads (omitting empty optional fields)")
    func allWriteActionPayloads() async throws {
        let taskCreatedJSON = """
            {
              "id": "task-900",
              "name": "Fix empty webhook payload",
              "state": "queued",
              "html_url": "https://github.com/acme-org/payments/copilot/tasks/task-900",
              "updated_at": "2026-12-06T15:00:00Z"
            }
            """
        let transport = FakeHTTPTransport(responses: [
            HTTPResponse(statusCode: 201),  // postComment
            HTTPResponse(statusCode: 200),  // updateIssueState (close)
            HTTPResponse(statusCode: 200),  // updatePullRequestState (reopen)
            HTTPResponse(statusCode: 200),  // submitPullRequestReview
            HTTPResponse(statusCode: 204),  // markNotificationDone
            HTTPResponse(statusCode: 201),  // assignIssueToCopilot
            HTTPResponse(statusCode: 201, body: Data(taskCreatedJSON.utf8)),  // startCopilotTask
        ])
        let client = makeClient(transport: transport)

        try await client.postComment(owner: "acme-org", repo: "payments", number: 884, body: "LGTM!")
        try await client.updateIssueState(
            owner: "acme-org", repo: "payments", number: 884, state: .closed, reason: .notPlanned)
        try await client.updatePullRequestState(owner: "acme-org", repo: "payments", number: 418, state: .open)
        try await client.submitPullRequestReview(
            owner: "acme-org", repo: "payments", number: 418, event: .requestChanges, body: "Cancel prior Task")
        try await client.markNotificationDone(threadID: "thread_99")
        try await client.assignIssueToCopilot(
            owner: "acme-org",
            repo: "payments",
            number: 884,
            assignment: CopilotIssueAssignment(
                targetRepo: "acme-org/payments",
                baseBranch: "main",
                customInstructions: "Add 0-byte test",
                customAgent: "   ",
                model: nil
            )
        )
        let created = try await client.startCopilotTask(
            owner: "acme-org",
            repo: "payments",
            request: StartCopilotTaskRequest(
                prompt: "Fix empty webhook payload", baseRef: "main", model: nil, customAgent: "security-reviewer")
        )

        let reqs = await transport.requests
        #expect(reqs.count == 7)

        // 1. Comment
        #expect(reqs[0].method == "POST")
        #expect(reqs[0].url.path == "/repos/acme-org/payments/issues/884/comments")
        #expect(String(decoding: reqs[0].body ?? Data(), as: UTF8.self).contains("LGTM!"))

        // 2. Close Issue with state_reason
        #expect(reqs[1].method == "PATCH")
        #expect(reqs[1].url.path == "/repos/acme-org/payments/issues/884")
        let issueBody = String(decoding: reqs[1].body ?? Data(), as: UTF8.self)
        #expect(issueBody.contains(#""state":"closed""#))
        #expect(issueBody.contains(#""state_reason":"not_planned""#))

        // 3. Reopen PR
        #expect(reqs[2].method == "PATCH")
        #expect(reqs[2].url.path == "/repos/acme-org/payments/pulls/418")
        #expect(String(decoding: reqs[2].body ?? Data(), as: UTF8.self).contains(#""state":"open""#))

        // 4. PR Review
        #expect(reqs[3].method == "POST")
        #expect(reqs[3].url.path == "/repos/acme-org/payments/pulls/418/reviews")
        #expect(String(decoding: reqs[3].body ?? Data(), as: UTF8.self).contains("REQUEST_CHANGES"))

        // 5. Mark Done (204 No Content)
        #expect(reqs[4].method == "DELETE")
        #expect(reqs[4].url.path == "/notifications/threads/thread_99")

        // 6. Assign Issue to Copilot (omits blank custom_agent & nil model)
        #expect(reqs[5].method == "POST")
        #expect(reqs[5].url.path == "/repos/acme-org/payments/issues/884/assignees")
        let assignBody = String(decoding: reqs[5].body ?? Data(), as: UTF8.self)
        #expect(assignBody.contains("copilot-swe-agent[bot]"))
        #expect(assignBody.contains("Add 0-byte test"))
        #expect(!assignBody.contains("custom_agent"))
        #expect(!assignBody.contains("model"))

        // 7. Start Standalone Copilot Task
        #expect(reqs[6].method == "POST")
        #expect(reqs[6].url.path == "/agents/repos/acme-org/payments/tasks")
        let startBody = String(decoding: reqs[6].body ?? Data(), as: UTF8.self)
        #expect(startBody.contains("security-reviewer"))
        #expect(!startBody.contains("model"))
        #expect(created.canonicalID == TaskCanonicalID("copilot:task-900"))
        #expect(created.copilotState == .queued)
    }

    @Test("Write mutations make strictly 1 attempt on HTTP 503 (zero auto-retries)")
    func zeroRetriesOnMutations() async {
        let transport = FakeHTTPTransport(responses: [
            HTTPResponse(statusCode: 503),
            HTTPResponse(statusCode: 201),
        ])
        let client = makeClient(transport: transport)

        await #expect(throws: GitHubAPIError.serverError(statusCode: 503, message: "HTTP 503")) {
            try await client.postComment(owner: "a", repo: "b", number: 1, body: "Never duplicate")
        }
        #expect(await transport.requests.count == 1)
    }

    @Test("Merging sends PUT .../merge with the chosen method and confirmed head SHA, and never retries")
    func mergePullRequestPayloadAndNoRetry() async throws {
        let transport = FakeHTTPTransport(responses: [
            HTTPResponse(statusCode: 200, body: Data(#"{"merged":true}"#.utf8)),
            HTTPResponse(statusCode: 409, body: Data(#"{"message":"Head branch was modified."}"#.utf8)),
            HTTPResponse(statusCode: 200),
        ])
        let client = makeClient(transport: transport)

        try await client.mergePullRequest(
            owner: "acme-org", repo: "payments", number: 418, method: .squash, expectedHeadSHA: "abc123")
        let merge = try #require(await transport.requests.first)
        #expect(merge.method == "PUT")
        #expect(merge.url.path == "/repos/acme-org/payments/pulls/418/merge")
        let body = String(decoding: merge.body ?? Data(), as: UTF8.self)
        #expect(body.contains(#""merge_method":"squash""#))
        #expect(body.contains(#""sha":"abc123""#))

        await #expect(throws: GitHubAPIError.serverError(statusCode: 409, message: "Head branch was modified.")) {
            try await client.mergePullRequest(
                owner: "acme-org", repo: "payments", number: 418, method: .merge, expectedHeadSHA: "stale")
        }
        #expect(await transport.requests.count == 2)
    }

    @Test("Approving and rerunning workflow runs hit exact REST paths with zero retries")
    func approveAndRerunWorkflowRuns() async throws {
        let transport = FakeHTTPTransport(responses: [
            HTTPResponse(statusCode: 201),
            HTTPResponse(statusCode: 201),
            HTTPResponse(statusCode: 503),
            HTTPResponse(statusCode: 201),
        ])
        let client = makeClient(transport: transport)

        try await client.approveWorkflowRun(owner: "acme-org", repo: "payments", runID: 47_914_497_704)
        try await client.rerunWorkflowRun(owner: "acme-org", repo: "payments", runID: 47_914_497_704)

        let reqs = await transport.requests
        #expect(reqs.count == 2)
        #expect(reqs[0].method == "POST")
        #expect(reqs[0].url.path == "/repos/acme-org/payments/actions/runs/47914497704/approve")
        #expect(reqs[1].method == "POST")
        #expect(reqs[1].url.path == "/repos/acme-org/payments/actions/runs/47914497704/rerun")

        await #expect(throws: GitHubAPIError.serverError(statusCode: 503, message: "HTTP 503")) {
            try await client.approveWorkflowRun(owner: "acme-org", repo: "payments", runID: 999)
        }
        #expect(await transport.requests.count == 3)
    }

    @Test(
        "REST operations map to their github.com page for Activity Log links",
        arguments: [
            ("PUT /repos/acme-org/payments/pulls/418/merge", "https://github.com/acme-org/payments/pull/418"),
            ("POST /repos/acme-org/payments/issues/884/comments", "https://github.com/acme-org/payments/issues/884"),
            (
                "GET /repos/acme-org/payments/commits/abc123/check-runs",
                "https://github.com/acme-org/payments/commit/abc123"
            ),
            (
                "POST /repos/acme-org/payments/actions/runs/47914497704/approve",
                "https://github.com/acme-org/payments/actions/runs/47914497704"
            ),
            (
                "POST /repos/acme-org/payments/actions/runs/47914497704/rerun",
                "https://github.com/acme-org/payments/actions/runs/47914497704"
            ),
            ("POST /agents/repos/acme-org/payments/tasks", "https://github.com/acme-org/payments"),
            ("GET /repos/acme-org/payments/branches?per_page=50", "https://github.com/acme-org/payments"),
        ]
    )
    func webLinksForOperations(operation: String, expected: String) {
        #expect(GitHubWebLinks.webURL(forOperation: operation) == URL(string: expected))
    }

    @Test(
        "Operations without a repository page get no link",
        arguments: [
            "GraphQL WorkspaceWork authoredPRs", "GET /notifications", "DELETE /notifications/threads/9",
            "GET /repos/a b/c",
        ]
    )
    func noWebLinkForOtherOperations(operation: String) {
        #expect(GitHubWebLinks.webURL(forOperation: operation) == nil)
    }
}
