package import Domain
package import Foundation

/// Implements all v1 GitHub in-app write actions with strictly 0 automatic retries (`isIdempotentRead: false`).
package actor GitHubActionClient: GitHubActionProviding {
    private let executor: GitHubRequestExecutor
    private let now: @Sendable () -> Date

    package init(
        executor: GitHubRequestExecutor,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.executor = executor
        self.now = now
    }

    package func postComment(owner: String, repo: String, number: Int, body: String) async throws {
        assertNotMainThread()
        let url = await executor.baseURL.appendingPathComponent("repos/\(owner)/\(repo)/issues/\(number)/comments")
        let payload = try JSONEncoder().encode(CommentBodyDTO(body: body))
        _ = try await executor.execute(
            method: "POST",
            url: url,
            operation: "POST /repos/\(owner)/\(repo)/issues/\(number)/comments",
            body: payload,
            isIdempotentRead: false
        )
    }

    package func updateIssueState(
        owner: String,
        repo: String,
        number: Int,
        state: IssueState,
        reason: IssueStateReason?
    ) async throws {
        assertNotMainThread()
        let url = await executor.baseURL.appendingPathComponent("repos/\(owner)/\(repo)/issues/\(number)")
        let payload = try JSONEncoder().encode(
            UpdateIssueStateDTO(
                state: state.rawValue,
                stateReason: state == .closed ? reason?.apiValue : nil
            )
        )
        _ = try await executor.execute(
            method: "PATCH",
            url: url,
            operation: "PATCH /repos/\(owner)/\(repo)/issues/\(number)",
            body: payload,
            isIdempotentRead: false
        )
    }

    package func updatePullRequestState(
        owner: String,
        repo: String,
        number: Int,
        state: PRState
    ) async throws {
        assertNotMainThread()
        let url = await executor.baseURL.appendingPathComponent("repos/\(owner)/\(repo)/pulls/\(number)")
        let payload = try JSONEncoder().encode(UpdatePRStateDTO(state: state.rawValue))
        _ = try await executor.execute(
            method: "PATCH",
            url: url,
            operation: "PATCH /repos/\(owner)/\(repo)/pulls/\(number)",
            body: payload,
            isIdempotentRead: false
        )
    }

    /// `expectedHeadSHA` makes GitHub reject the merge (`409`) if the PR changed after the user confirmed it.
    package func mergePullRequest(
        owner: String,
        repo: String,
        number: Int,
        method: MergeMethod,
        expectedHeadSHA: String
    ) async throws {
        assertNotMainThread()
        let url = await executor.baseURL.appendingPathComponent("repos/\(owner)/\(repo)/pulls/\(number)/merge")
        let payload = try JSONEncoder().encode(MergePullRequestDTO(mergeMethod: method.apiValue, sha: expectedHeadSHA))
        _ = try await executor.execute(
            method: "PUT",
            url: url,
            operation: "PUT /repos/\(owner)/\(repo)/pulls/\(number)/merge",
            body: payload,
            isIdempotentRead: false
        )
    }

    package func approveWorkflowRun(owner: String, repo: String, runID: Int) async throws {
        assertNotMainThread()
        let url = await executor.baseURL.appendingPathComponent("repos/\(owner)/\(repo)/actions/runs/\(runID)/approve")
        _ = try await executor.execute(
            method: "POST",
            url: url,
            operation: "POST /repos/\(owner)/\(repo)/actions/runs/\(runID)/approve",
            isIdempotentRead: false
        )
    }

    package func rerunWorkflowRun(owner: String, repo: String, runID: Int) async throws {
        assertNotMainThread()
        let url = await executor.baseURL.appendingPathComponent("repos/\(owner)/\(repo)/actions/runs/\(runID)/rerun")
        _ = try await executor.execute(
            method: "POST",
            url: url,
            operation: "POST /repos/\(owner)/\(repo)/actions/runs/\(runID)/rerun",
            isIdempotentRead: false
        )
    }

    package func submitPullRequestReview(
        owner: String,
        repo: String,
        number: Int,
        event: ReviewEvent,
        body: String?
    ) async throws {
        assertNotMainThread()
        let url = await executor.baseURL.appendingPathComponent("repos/\(owner)/\(repo)/pulls/\(number)/reviews")
        let trimmed = body?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBody = (trimmed?.isEmpty == false) ? trimmed : nil
        let payload = try JSONEncoder().encode(SubmitPRReviewDTO(event: event.apiValue, body: resolvedBody))
        _ = try await executor.execute(
            method: "POST",
            url: url,
            operation: "POST /repos/\(owner)/\(repo)/pulls/\(number)/reviews",
            body: payload,
            isIdempotentRead: false
        )
    }

    package func markNotificationDone(threadID: String) async throws {
        assertNotMainThread()
        let url = await executor.baseURL.appendingPathComponent("notifications/threads/\(threadID)")
        _ = try await executor.execute(
            method: "DELETE",
            url: url,
            operation: "DELETE /notifications/threads/\(threadID)",
            isIdempotentRead: false
        )
    }

    package func assignIssueToCopilot(
        owner: String,
        repo: String,
        number: Int,
        assignment: CopilotIssueAssignment
    ) async throws {
        assertNotMainThread()
        let url = await executor.baseURL.appendingPathComponent("repos/\(owner)/\(repo)/issues/\(number)/assignees")
        let dto = AssignCopilotIssueDTO(
            assignees: ["copilot-swe-agent[bot]"],
            agentAssignment: AssignCopilotIssueDTO.AgentAssignmentDTO(
                targetRepo: Self.nonEmpty(assignment.targetRepo),
                baseBranch: Self.nonEmpty(assignment.baseBranch),
                customInstructions: Self.nonEmpty(assignment.customInstructions),
                customAgent: Self.nonEmpty(assignment.customAgent),
                model: Self.nonEmpty(assignment.model)
            )
        )
        let payload = try JSONEncoder().encode(dto)
        _ = try await executor.execute(
            method: "POST",
            url: url,
            operation: "POST /repos/\(owner)/\(repo)/issues/\(number)/assignees",
            body: payload,
            isIdempotentRead: false
        )
    }

    package func startCopilotTask(
        owner: String,
        repo: String,
        request: StartCopilotTaskRequest
    ) async throws -> TaskItem {
        assertNotMainThread()
        let url = await executor.baseURL.appendingPathComponent("agents/repos/\(owner)/\(repo)/tasks")
        let dto = StartCopilotTaskDTO(
            prompt: request.prompt,
            baseRef: Self.nonEmpty(request.baseRef),
            model: Self.nonEmpty(request.model),
            customAgent: Self.nonEmpty(request.customAgent),
            createPullRequest: request.createPullRequest
        )
        let payload = try JSONEncoder().encode(dto)
        let response = try await executor.execute(
            method: "POST",
            url: url,
            operation: "POST /agents/repos/\(owner)/\(repo)/tasks",
            body: payload,
            isIdempotentRead: false
        )

        let created: CopilotTaskDTO
        do {
            created = try JSONDecoder().decode(CopilotTaskDTO.self, from: response.body)
        } catch {
            throw GitHubAPIError.decoding(
                endpoint: "POST /agents/repos/\(owner)/\(repo)/tasks",
                message: error.localizedDescription
            )
        }

        let state = created.state.flatMap(CopilotSessionState.init(rawValue:)) ?? .queued
        let timestamp = SyncMappers.parseISO8601(created.updatedAt) ?? now()
        let itemURL =
            created.htmlURL.flatMap(URL.init(string:))
            ?? URL(string: "https://github.com/\(owner)/\(repo)/copilot/tasks/\(created.id)")!

        return TaskItem(
            canonicalID: TaskCanonicalID("copilot:\(created.id)"),
            repoOwner: owner,
            repoName: repo,
            kind: .copilotSession,
            number: nil,
            title: created.name ?? request.prompt,
            url: itemURL,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.copilotAgentTask(taskID: created.id)],
            isOpen: true,
            updatedAt: timestamp,
            lastHumanActivityAt: timestamp,
            copilotState: state
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

extension MergeMethod {
    /// `merge_method` value for `PUT /repos/{owner}/{repo}/pulls/{number}/merge`.
    var apiValue: String {
        switch self {
        case .merge: "merge"
        case .squash: "squash"
        case .rebase: "rebase"
        }
    }
}

extension ReviewEvent {
    /// `event` value for `POST /repos/{owner}/{repo}/pulls/{number}/reviews`.
    var apiValue: String {
        switch self {
        case .approve: "APPROVE"
        case .requestChanges: "REQUEST_CHANGES"
        case .comment: "COMMENT"
        }
    }
}

extension IssueStateReason {
    /// `state_reason` value for `PATCH /repos/{owner}/{repo}/issues/{number}`.
    var apiValue: String {
        switch self {
        case .completed: "completed"
        case .notPlanned: "not_planned"
        }
    }
}

private struct CommentBodyDTO: Encodable {
    let body: String
}

private struct UpdateIssueStateDTO: Encodable {
    let state: String
    let stateReason: String?

    enum CodingKeys: String, CodingKey {
        case state
        case stateReason = "state_reason"
    }
}

private struct UpdatePRStateDTO: Encodable {
    let state: String
}

private struct SubmitPRReviewDTO: Encodable {
    let event: String
    let body: String?
}

private struct AssignCopilotIssueDTO: Encodable {
    struct AgentAssignmentDTO: Encodable {
        let targetRepo: String?
        let baseBranch: String?
        let customInstructions: String?
        let customAgent: String?
        let model: String?

        enum CodingKeys: String, CodingKey {
            case targetRepo = "target_repo"
            case baseBranch = "base_branch"
            case customInstructions = "custom_instructions"
            case customAgent = "custom_agent"
            case model
        }
    }

    let assignees: [String]
    let agentAssignment: AgentAssignmentDTO

    enum CodingKeys: String, CodingKey {
        case assignees
        case agentAssignment = "agent_assignment"
    }
}

private struct StartCopilotTaskDTO: Encodable {
    let prompt: String
    let baseRef: String?
    let model: String?
    let customAgent: String?
    let createPullRequest: Bool

    enum CodingKeys: String, CodingKey {
        case prompt
        case baseRef = "base_ref"
        case model
        case customAgent = "custom_agent"
        case createPullRequest = "create_pull_request"
    }
}
