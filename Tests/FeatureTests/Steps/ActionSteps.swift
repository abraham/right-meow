import AppCore
import Domain
import Foundation
import GitHubAPI

enum ActionSteps {
    /// Feature specs name reviews and close reasons by their GitHub API values.
    private static let reviewEvents: [String: ReviewEvent] = [
        "APPROVE": .approve,
        "REQUEST_CHANGES": .requestChanges,
        "COMMENT": .comment,
    ]
    private static let issueStateReasons: [String: IssueStateReason] = [
        "completed": .completed,
        "not_planned": .notPlanned,
    ]

    static func register(into registry: StepRegistry) {
        registry.register(#"I submit a "([^"]+)" review on PR #(\d+) with body "([^"]+)""#) { world, match in
            guard let event = reviewEvents[match[0]] else {
                throw StepError.assertionFailed("Unknown ReviewEvent: \(match[0])")
            }
            let num = Int(match[1])!
            let body = match[2]
            let taskID = try await findTaskID(number: num, in: world)
            await world.container.handle(.submitPRReview(taskID: taskID, event: event, body: body))
        }

        registry.register(#"I close issue #(\d+) as "([^"]+)""#) { world, match in
            let num = Int(match[0])!
            let reason = issueStateReasons[match[1]]
            let taskID = try await findTaskID(number: num, in: world)
            await world.container.handle(.closeOrReopenTask(taskID: taskID, isClosing: true, issueReason: reason))
        }

        registry.register(#"I undo closing issue #(\d+)"#) { world, match in
            let num = Int(match[0])!
            let id = TaskCanonicalID("issue:abraham/right-meow#\(num)")
            await world.container.handle(.undoCloseReopen(taskID: id))
        }

        registry.register(#"I mark the focused notification done"#) { world, _ in
            let snap = await world.container.snapshot()
            guard case .success(let queue, _) = snap.workspace.loadState,
                let focused = queue.focusedTask
            else {
                throw StepError.assertionFailed("No focused notification task to mark done")
            }
            await world.container.handle(.markNotificationDone(taskID: focused.id))
        }

        registry.register(#"I skip the focused task"#) { world, _ in
            await world.container.handle(.skipFocusedTask)
        }

        registry.register(#"I snooze issue #(\d+) for (\d+) minutes"#) { world, match in
            let num = Int(match[0])!
            let minutes = Double(match[1])!
            let taskID = try await findTaskID(number: num, in: world)
            await world.container.handle(
                .snoozeTask(taskID: taskID, until: world.clock.now().addingTimeInterval(minutes * 60)))
        }

        registry.register(#"I assign issue #(\d+) to Copilot on branch "([^"]+)" with instructions "([^"]+)""#) {
            world, match in
            let num = Int(match[0])!
            let branch = match[1]
            let instructions = match[2]
            let taskID = try await findTaskID(number: num, in: world)
            await world.container.handle(
                .assignIssueToCopilot(
                    taskID: taskID,
                    assignment: CopilotIssueAssignment(
                        targetRepo: "acme-org/api",
                        baseBranch: branch,
                        customInstructions: instructions
                    )
                )
            )
        }

        registry.register(
            #"I start a standalone Copilot task in "([^/]+)/([^"]+)" on branch "([^"]+)" with prompt "([^"]+)""#
        ) { world, match in
            await world.container.handle(
                .startStandaloneCopilotTask(
                    owner: match[0],
                    repo: match[1],
                    request: StartCopilotTaskRequest(prompt: match[3], baseRef: match[2])
                )
            )
        }

        registry.register(#"the action state should be "failed" preserving draft "([^"]+)""#) { world, match in
            let expectedDraft = match[0]
            let snap = await world.container.snapshot()
            guard case .failed(_, let preserved) = snap.action, preserved == expectedDraft else {
                throw StepError.assertionFailed("Expected .failed preserving '\(expectedDraft)', got \(snap.action)")
            }
        }

        registry.register(#"the action state should be "succeeded""#) { world, _ in
            let snap = await world.container.snapshot()
            guard case .succeeded = snap.action else {
                throw StepError.assertionFailed("Expected .succeeded, got \(snap.action)")
            }
        }

        registry.register(#"GitHub received (POST|PATCH|DELETE|GET) "([^"]+)""#) { world, match in
            let method = match[0]
            let path = match[1]
            let calls = await world.transport.calls()
            guard calls.contains(where: { $0.method == method && $0.path.hasSuffix(path) }) else {
                throw StepError.assertionFailed(
                    "Expected \(method) \(path), recorded: \(calls.map { "\($0.method) \($0.path)" })")
            }
        }

        registry.register(#"GitHub received (POST|PATCH) "([^"]+)" containing "([^"]+)""#) { world, match in
            let method = match[0]
            let path = match[1]
            let needle = match[2]
            let calls = await world.transport.calls()
            guard
                calls.contains(where: { $0.method == method && $0.path.hasSuffix(path) && $0.bodyText.contains(needle) }
                )
            else {
                throw StepError.assertionFailed("Expected \(method) \(path) containing '\(needle)'")
            }
        }
    }

    private static func findTaskID(number: Int, in world: TestWorld) async throws -> TaskCanonicalID {
        let snap = await world.container.snapshot()
        guard case .success(let queue, _) = snap.workspace.loadState,
            let match = queue.rankedTasks.first(where: { $0.item.number == number })
        else {
            throw StepError.assertionFailed("Could not find task #\(number) in current queue")
        }
        return match.id
    }
}
