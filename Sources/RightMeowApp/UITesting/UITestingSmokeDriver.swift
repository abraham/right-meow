#if UITesting
    import AppKit
    import Foundation
    import SwiftUI
    import Domain
    import AppCore
    import UI
    import AppComposition

    struct SmokeScenarioResult: Encodable {
        let scenario: String
        let passed: Bool
        let durationMs: Int
        let checks: [String]
        let error: String?
    }

    enum SmokeAssertionError: Error, CustomStringConvertible {
        case failed(String)

        var description: String {
            switch self {
            case .failed(let message): message
            }
        }
    }

    /// Runs deterministic end-to-end UI smoke scenarios inside the compiled `RightMeow` binary,
    /// exercising the real `AppCoreBridge` + `DisplaySnapshotBuilder` + `@MainActor AppUIStore` + `RootView` SwiftUI layout pass.
    @MainActor
    enum UITestingSmokeDriver {
        static func runAndExit(options: UITestingLaunchOptions) -> Never {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)

            if let unknown = options.unknownScenarioName {
                emitResult(
                    SmokeScenarioResult(
                        scenario: unknown,
                        passed: false,
                        durationMs: 0,
                        checks: [],
                        error:
                            "Unknown --scenario value '\(unknown)'. Valid: \(UITestingScenario.allCases.map(\.rawValue).joined(separator: ", "))"
                    )
                )
                exit(2)
            }

            let scenario = options.scenario ?? .authenticatedFocus
            var finishedResult: SmokeScenarioResult?

            Task { @MainActor in
                finishedResult = await execute(scenario: scenario, reduceMotion: options.reduceMotion)
            }

            let deadline = Date().addingTimeInterval(15)
            while finishedResult == nil && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }

            let result =
                finishedResult
                ?? SmokeScenarioResult(
                    scenario: scenario.rawValue,
                    passed: false,
                    durationMs: 15_000,
                    checks: [],
                    error: "Timed out waiting for UI smoke scenario '\(scenario.rawValue)'"
                )
            emitResult(result)
            exit(result.passed ? 0 : 1)
        }

        private static func execute(scenario: UITestingScenario, reduceMotion: Bool) async -> SmokeScenarioResult {
            let start = ContinuousClock.now
            var checks: [String] = []

            do {
                let launchOptions = UITestingLaunchOptions(
                    isUITesting: true,
                    scenario: scenario,
                    unknownScenarioName: nil,
                    smokeVerify: true,
                    reduceMotion: reduceMotion
                )
                let bridge = AppCoreBridge()
                let store = AppUIStore { intent in
                    bridge.enqueue(intent)
                }

                // Host the real SwiftUI RootView in an offscreen NSHostingView so layout & view-body evaluation run for real.
                let hostingView = NSHostingView(rootView: RootView(store: store))
                hostingView.frame = NSRect(x: 0, y: 0, width: 960, height: 680)

                await bridge.start(attaching: store) {
                    try await AppDependencies.forLaunch(launchOptions)
                }
                renderPass(hostingView)

                switch scenario {
                case .storageUnavailable:
                    try await waitUntil("storage recovery screen") { store.startupFailure != nil }
                    renderPass(hostingView)
                    guard store.snapshot.auth == .unknown else {
                        throw SmokeAssertionError.failed("App started despite storage failure: \(store.snapshot.auth)")
                    }
                    checks.append("Rendered storage recovery screen instead of starting on in-memory storage")

                    store.send(.retryStartup)
                    try await waitUntil("startup after Try Again") {
                        store.startupFailure == nil && store.snapshot.auth == .signedOut
                    }
                    renderPass(hostingView)
                    checks.append("Try Again reopened storage and continued to Onboarding")

                case .onboarding:
                    try await waitUntil("onboarding signedOut") { store.snapshot.auth == .signedOut }
                    renderPass(hostingView)
                    checks.append("Rendered Onboarding screen with scope explanation")

                    store.send(.startDeviceSignIn)
                    try await waitUntil("device verification code") {
                        if case .verifyingDevice(let challenge, _) = store.snapshot.auth {
                            return challenge.userCode == "WDJB-MJHT"
                        }
                        return false
                    }
                    renderPass(hostingView)
                    checks.append("Sign In transitioned to Device Verification screen (code WDJB-MJHT)")

                case .authenticatedFocus:
                    let queue = try await waitForFocusedQueue(store, expectedNumber: 420)
                    renderPass(hostingView)
                    guard let card = queue.focusedCard else {
                        throw SmokeAssertionError.failed("Missing focused card")
                    }
                    guard
                        card.reasons.contains(where: {
                            $0.badgeText.localizedCaseInsensitiveContains("Copilot waiting")
                        })
                    else {
                        throw SmokeAssertionError.failed("Expected 'Copilot waiting' ranking reason on PR #420")
                    }
                    guard queue.nextUpSummary?.contains("#418") == true else {
                        throw SmokeAssertionError.failed(
                            "Expected Next Up to include PR #418, got \(queue.nextUpSummary ?? "nil")")
                    }
                    try await waitUntil("enriched PR branch context bullet") {
                        if case .success(let enrichedQueue, _) = store.snapshot.workspaceState,
                            let enrichedCard = enrichedQueue.focusedCard
                        {
                            return enrichedCard.contextBullets.contains {
                                $0.id == "branch" && $0.plainText.contains("feat/fix-race")
                            }
                        }
                        return false
                    }
                    renderPass(hostingView)
                    checks.append(
                        "Focused PR #420 with 'Copilot waiting for you' badge, enriched branch detail, and Next Up PR #418"
                    )

                case .workspaceSwitch:
                    _ = try await waitForFocusedQueue(store, expectedNumber: 12)
                    renderPass(hostingView)
                    checks.append("Initial Personal workspace focused Issue #12")

                    store.toggleWorkspaceSwitcher()
                    renderPass(hostingView)
                    store.isWorkspaceSwitcherPresented = false
                    store.send(.selectWorkspace(.organization(login: "acme-org")))

                    let orgQueue = try await waitForFocusedQueue(store, expectedNumber: 700)
                    renderPass(hostingView)
                    guard orgQueue.scopeTitle == "acme-org" else {
                        throw SmokeAssertionError.failed(
                            "Expected active scope title 'acme-org', got \(orgQueue.scopeTitle)")
                    }
                    checks.append("Switched workspace from Personal to acme-org and focused PR #700")

                case .activityLog:
                    _ = try await waitForFocusedQueue(store, expectedNumber: 420)
                    guard !store.snapshot.activityLog.isVisible else {
                        throw SmokeAssertionError.failed("Expected Activity Log sidebar collapsed initially")
                    }
                    if case .success(_, let meta) = store.snapshot.workspaceState {
                        guard !meta.partialWarnings.isEmpty else {
                            throw SmokeAssertionError.failed(
                                "Expected partial warning from rate-limited /notifications")
                        }
                    }

                    store.send(.toggleSidebar)
                    try await waitUntil("activity sidebar visible") {
                        store.snapshot.activityLog.isVisible && !store.snapshot.activityLog.entries.isEmpty
                    }
                    renderPass(hostingView)
                    checks.append(
                        "Toggled Activity Log sidebar open with \(store.snapshot.activityLog.entries.count) entries and partial warning badge"
                    )

                    store.send(.toggleSidebar)
                    try await waitUntil("activity sidebar collapsed") { !store.snapshot.activityLog.isVisible }
                    renderPass(hostingView)
                    checks.append("Toggled Activity Log sidebar closed cleanly")

                case .reviewErrorDraft:
                    let queue = try await waitForFocusedQueue(store, expectedNumber: 418)
                    guard let card = queue.focusedCard else {
                        throw SmokeAssertionError.failed("Missing PR #418 card")
                    }
                    let draft = "Please cancel the prior Task"
                    store.openInlineComposer(for: card, mode: .requestChanges)
                    store.inlineComposer?.draftText = draft
                    renderPass(hostingView)

                    store.send(.submitPRReview(taskID: card.id, event: .requestChanges, body: draft))
                    try await waitUntil("action failed 422") {
                        if case .failed(let error, _) = store.snapshot.actionState {
                            return error.message.localizedCaseInsensitiveContains("already closed")
                        }
                        return false
                    }
                    renderPass(hostingView)
                    guard store.inlineComposer?.draftText == draft else {
                        throw SmokeAssertionError.failed("Draft text was lost after HTTP 422 failure")
                    }
                    checks.append("HTTP 422 review failure preserved composer draft text verbatim")

                case .snoozeToEmpty:
                    let queue = try await waitForFocusedQueue(store, expectedNumber: 101)
                    guard let card = queue.focusedCard else {
                        throw SmokeAssertionError.failed("Missing Issue #101 card")
                    }
                    let snoozeUntil = UITestingFixtureSeeder.fixedDate.addingTimeInterval(3_600)
                    store.send(.snoozeFocusedTask(taskID: card.id, until: snoozeUntil))
                    try await waitUntil("inbox zero after snooze") {
                        if case .success(let updated, _) = store.snapshot.workspaceState {
                            return updated.isEmpty && updated.snoozedCount == 1 && store.snoozedItems.count == 1
                        }
                        return false
                    }
                    renderPass(hostingView)
                    checks.append(
                        "Snoozed Issue #101 and transitioned to Empty / All Caught Up view (1 snoozed populated in store)"
                    )

                case .copilotAvailable:
                    let queue = try await waitForFocusedQueue(store, expectedNumber: 884)
                    guard let card = queue.focusedCard else {
                        throw SmokeAssertionError.failed("Missing Issue #884 card")
                    }
                    store.openCopilotDelegation(for: card)
                    try await waitUntil("copilot available") {
                        store.copilotDelegation?.availability == .available
                    }
                    renderPass(hostingView)
                    guard store.copilotDelegation?.availableCustomAgents.contains("test-writer") == true else {
                        throw SmokeAssertionError.failed(
                            "Expected custom agent 'test-writer' from RepoCopilotCapability")
                    }
                    checks.append("Copilot delegation sheet resolved available state with custom agent 'test-writer'")

                case .copilotUnavailable:
                    let queue = try await waitForFocusedQueue(store, expectedNumber: 884)
                    guard let card = queue.focusedCard else {
                        throw SmokeAssertionError.failed("Missing Issue #884 card")
                    }
                    store.openCopilotDelegation(for: card)
                    try await waitUntil("copilot unavailable fallback") {
                        if case .unavailable(let repo, _) = store.copilotDelegation?.availability {
                            return repo == "acme-org/payments"
                        }
                        return false
                    }
                    renderPass(hostingView)
                    checks.append(
                        "Copilot delegation sheet resolved suggestedActors-unavailable fallback for acme-org/payments")

                case .rapidTriage:
                    _ = try await waitForFocusedQueue(store, expectedNumber: 201)
                    var seenNumbers: [Int] = [201]
                    for step in 0..<4 {
                        store.send(.skipFocusedTask)
                        let previous = seenNumbers.last ?? 0
                        try await waitUntil("skip step \(step + 1)") {
                            if case .success(let queue, _) = store.snapshot.workspaceState,
                                let num = queue.focusedCard?.number
                            {
                                return num != previous
                            }
                            return false
                        }
                        if case .success(let queue, _) = store.snapshot.workspaceState,
                            let num = queue.focusedCard?.number
                        {
                            seenNumbers.append(num)
                        }
                        renderPass(hostingView)
                    }
                    guard Set(seenNumbers).count == 5 else {
                        throw SmokeAssertionError.failed(
                            "Expected 5 distinct tasks during rapid skip triage, saw \(seenNumbers)")
                    }
                    if reduceMotion {
                        let resolved = Motion.resolve(Motion.cardSwap, reduceMotion: true)
                        guard resolved == Motion.reduced else {
                            throw SmokeAssertionError.failed("Expected Reduce Motion to resolve to Motion.reduced")
                        }
                        checks.append("Reduce Motion animation tokens resolved safely without spring bounce")
                    }
                    checks.append("Rapid Skip triage cycled smoothly across 5 tasks: \(seenNumbers)")
                }

                await bridge.shutdown()
                let elapsed = ContinuousClock.now - start
                let ms = Int(
                    elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
                return SmokeScenarioResult(
                    scenario: scenario.rawValue,
                    passed: true,
                    durationMs: max(ms, 1),
                    checks: checks,
                    error: nil
                )
            } catch {
                let elapsed = ContinuousClock.now - start
                let ms = Int(
                    elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
                return SmokeScenarioResult(
                    scenario: scenario.rawValue,
                    passed: false,
                    durationMs: max(ms, 1),
                    checks: checks,
                    error: String(describing: error)
                )
            }
        }

        private static func renderPass(_ hostingView: NSHostingView<RootView>) {
            hostingView.layoutSubtreeIfNeeded()
            _ = hostingView.fittingSize
        }

        private static func waitForFocusedQueue(
            _ store: AppUIStore,
            expectedNumber: Int
        ) async throws -> FocusQueueSnapshot {
            try await waitUntil("focused task #\(expectedNumber)") {
                if case .success(let queue, let meta) = store.snapshot.workspaceState,
                    !meta.isRefreshing,
                    queue.focusedCard?.number == expectedNumber
                {
                    return true
                }
                return false
            }
            guard case .success(let queue, _) = store.snapshot.workspaceState else {
                throw SmokeAssertionError.failed("Workspace did not reach .success for #\(expectedNumber)")
            }
            return queue
        }

        private static func waitUntil(
            _ description: String,
            timeoutSeconds: TimeInterval = 5.0,
            condition: @MainActor () -> Bool
        ) async throws {
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while Date() < deadline {
                if condition() {
                    return
                }
                try await Task.sleep(for: .milliseconds(15))
            }
            throw SmokeAssertionError.failed("Timed out waiting for: \(description)")
        }

        private static func emitResult(_ result: SmokeScenarioResult) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            if let data = try? encoder.encode(result), let json = String(data: data, encoding: .utf8) {
                print(json)
                fflush(stdout)
            }
        }
    }
#endif
