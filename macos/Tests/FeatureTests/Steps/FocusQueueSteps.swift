import AppCore
import Domain
import Foundation

enum FocusQueueSteps {
    static func register(into registry: StepRegistry) {
        registry.register(#"I (?:load|switch to) (?:the )?(?:workspace )?"([^"]+)"(?: workspace)?"#) { world, match in
            let scope = AuthSteps.resolveScope(match[0], currentLogin: "abraham")
            await world.container.handle(.selectWorkspace(scope))
            await world.container.waitForWorkspaceSync()
        }

        registry.register(#"I begin switching to workspace "([^"]+)""#) { world, match in
            let scope = AuthSteps.resolveScope(match[0], currentLogin: "abraham")
            await world.container.handle(.selectWorkspace(scope))
        }

        registry.register(#"I refresh the current workspace"#) { world, _ in
            await world.container.handle(.refreshWorkspace)
            await world.container.waitForWorkspaceSync()
        }

        registry.register(#"I switch the ranking preset to "([^"]+)""#) { world, match in
            guard let preset = RankingPreset(rawValue: match[0]) else {
                throw StepError.assertionFailed("Unknown RankingPreset: \(match[0])")
            }
            var policy = await world.container.snapshot().preferences.rankingPolicy
            policy.preset = preset
            await world.container.handle(.updateRankingPolicy(policy))
        }

        registry.register(#"the load state should be "success""#) { world, _ in
            let snap = await world.container.snapshot()
            guard case .success = snap.workspace.loadState else {
                throw StepError.assertionFailed("Expected .success, got \(snap.workspace.loadState)")
            }
        }

        registry.register(#"the load state should be "success" with refreshing disabled"#) { world, _ in
            let snap = await world.container.snapshot()
            guard case .success(_, let meta) = snap.workspace.loadState, !meta.isRefreshing else {
                throw StepError.assertionFailed(
                    "Expected .success(isRefreshing: false), got \(snap.workspace.loadState)")
            }
        }

        registry.register(#"the load state should be refreshing with focused task (?:PR|issue) #(\d+)"#) {
            world, match in
            let expectedNum = Int(match[0])!
            let snap = await world.container.snapshot()
            guard case .success(let queue, let meta) = snap.workspace.loadState,
                meta.isRefreshing,
                queue.focusedTask?.item.number == expectedNum
            else {
                throw StepError.assertionFailed(
                    "Expected refreshing with #\(expectedNum), got \(snap.workspace.loadState)")
            }
        }

        registry.register(#"the load state should be "success" with partial warnings"#) { world, _ in
            let snap = await world.container.snapshot()
            guard case .success(_, let meta) = snap.workspace.loadState, !meta.partialWarnings.isEmpty else {
                throw StepError.assertionFailed(
                    "Expected .success with partial warnings, got \(snap.workspace.loadState)")
            }
        }

        registry.register(#"the partial warnings should mention "([^"]+)""#) { world, match in
            let needle = match[0]
            let snap = await world.container.snapshot()
            guard case .success(_, let meta) = snap.workspace.loadState,
                meta.partialWarnings.contains(where: { $0.message.localizedCaseInsensitiveContains(needle) })
            else {
                throw StepError.assertionFailed("Expected partial warnings mentioning '\(needle)'")
            }
        }

        registry.register(#"the load state should be "success" with an empty queue"#) { world, _ in
            let snap = await world.container.snapshot()
            guard case .success(let queue, _) = snap.workspace.loadState, queue.rankedTasks.isEmpty else {
                throw StepError.assertionFailed("Expected empty queue, got \(snap.workspace.loadState)")
            }
        }

        registry.register(#"the load state should be "failure" with SSO retry URL "([^"]+)""#) { world, match in
            let expectedURL = URL(string: match[0])!
            let snap = await world.container.snapshot()
            guard case .failure(_, _, let retry) = snap.workspace.loadState,
                retry.kind == .openSSO(expectedURL)
            else {
                throw StepError.assertionFailed(
                    "Expected .failure with .openSSO(\(expectedURL)), got \(snap.workspace.loadState)")
            }
        }

        registry.register(#"the focused task should be (?:PR|issue) #(\d+)"#) { world, match in
            let expectedNum = Int(match[0])!
            let snap = await world.container.snapshot()
            guard case .success(let queue, _) = snap.workspace.loadState,
                queue.focusedTask?.item.number == expectedNum
            else {
                throw StepError.assertionFailed("Expected focused #\(expectedNum), got \(snap.workspace.loadState)")
            }
        }

        registry.register(#"the next queued task should be (?:PR|issue) #(\d+)"#) { world, match in
            let expectedNum = Int(match[0])!
            let snap = await world.container.snapshot()
            guard case .success(let queue, _) = snap.workspace.loadState,
                queue.nextUpTask?.item.number == expectedNum
            else {
                throw StepError.assertionFailed("Expected next up #\(expectedNum), got \(snap.workspace.loadState)")
            }
        }

        registry.register(#"the ranking reasons should include "([^"]+)""#) { world, match in
            let expected = match[0]
            let snap = await world.container.snapshot()
            guard case .success(let queue, _) = snap.workspace.loadState,
                let reasons = queue.focusedTask?.reasons,
                reasons.contains(where: { $0.badgeText == expected })
            else {
                throw StepError.assertionFailed("Expected ranking reason '\(expected)'")
            }
        }

        registry.register(#"the queue should contain (\d+) task for (?:PR|issue) #(\d+)"#) { world, match in
            let expectedCount = Int(match[0])!
            let num = Int(match[1])!
            let snap = await world.container.snapshot()
            guard case .success(let queue, _) = snap.workspace.loadState else {
                throw StepError.assertionFailed("Expected .success")
            }
            let matching = queue.rankedTasks.filter { $0.item.number == num }
            guard matching.count == expectedCount else {
                throw StepError.assertionFailed(
                    "Expected \(expectedCount) task(s) for #\(num), found \(matching.count)")
            }
        }

        registry.register(#"the focused task sources should include "([^"]+)", "([^"]+)", and "([^"]+)""#) {
            world, match in
            let snap = await world.container.snapshot()
            guard case .success(let queue, _) = snap.workspace.loadState,
                let sources = queue.focusedTask?.item.sources
            else {
                throw StepError.assertionFailed("Expected focused task with sources")
            }
            let labels = Set(
                sources.map { source -> String in
                    switch source {
                    case .authoredPR: "authoredPR"
                    case .assignedPR: "assignedPR"
                    case .assignedIssue: "assignedIssue"
                    case .reviewRequestedDirectly: "reviewRequestedDirectly"
                    case .reviewRequestedViaTeam: "reviewRequestedViaTeam"
                    case .directMention: "directMention"
                    case .unreadNotification: "unreadNotification"
                    case .copilotAgentTask: "copilotAgentTask"
                    case .ownedRepository: "ownedRepository"
                    }
                })
            for required in [match[0], match[1], match[2]] where !labels.contains(required) {
                throw StepError.assertionFailed("Missing expected source '\(required)'; got \(labels)")
            }
        }

        registry.register(#"the queue should not contain (?:PR|issue) #(\d+)"#) { world, match in
            let forbidden = Int(match[0])!
            let snap = await world.container.snapshot()
            if case .success(let queue, _) = snap.workspace.loadState,
                queue.rankedTasks.contains(where: { $0.item.number == forbidden })
            {
                throw StepError.assertionFailed("Queue unexpectedly contained #\(forbidden)")
            }
        }

        registry.register(#"the active workspace should be "([^"]+)""#) { world, match in
            let expected = AuthSteps.resolveScope(match[0], currentLogin: "abraham")
            let actual = await world.container.snapshot().workspace.activeScope
            guard actual == expected else {
                throw StepError.assertionFailed("Expected activeScope \(expected), got \(String(describing: actual))")
            }
        }

        registry.register(#"the saved last workspace preference should be "([^"]+)""#) { world, match in
            let expected = AuthSteps.resolveScope(match[0], currentLogin: "abraham")
            let saved = await world.preferencesStore.load().lastWorkspaceScope
            guard saved == expected else {
                throw StepError.assertionFailed(
                    "Expected saved preference \(expected), got \(String(describing: saved))")
            }
        }
    }
}
