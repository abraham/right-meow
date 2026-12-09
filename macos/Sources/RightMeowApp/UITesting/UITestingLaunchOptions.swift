#if UITesting
    import Foundation

    /// Deterministic UI testing scenarios aligned with `docs/testing.md` §4.
    enum UITestingScenario: String, CaseIterable, Sendable {
        /// 1. Unauthenticated launch showing Onboarding; Sign In transitions to Device Flow verification.
        case onboarding = "onboarding"
        /// 2. Authenticated launch rendering the Focus Card with ranking reasons and primary actions.
        case authenticatedFocus = "authenticated-focus"
        /// 3. Header Workspace Switcher changes between Personal and acme-org and updates the Focus Card.
        case workspaceSwitch = "workspace-switch"
        /// 4. Activity Log sidebar toggles cleanly and shows recent API traces and warnings.
        case activityLog = "activity-log"
        /// 5. Inline PR Review composer preserves typed draft text on mocked HTTP 422 failure.
        case reviewErrorDraft = "review-error-draft"
        /// 6. Snooze popover transitions smoothly to Empty / All Caught Up view.
        case snoozeToEmpty = "snooze-to-empty"
        /// 7a. Copilot delegation sheet renders available state (`suggestedActors` includes `copilot-swe-agent`).
        case copilotAvailable = "copilot-available"
        /// 7b. Copilot delegation sheet renders `suggestedActors`-unavailable fallback state.
        case copilotUnavailable = "copilot-unavailable"
        /// 8. Rapid triage (`Skip →` repeated) and Reduce Motion mode remain responsive without blocking input.
        case rapidTriage = "rapid-triage"
        /// 9. Local storage fails to open on first launch: the recovery screen renders, and Try Again continues to Onboarding.
        case storageUnavailable = "storage-unavailable"

        /// Scenarios that launch with a saved GitHub session.
        var startsSignedIn: Bool {
            switch self {
            case .onboarding, .storageUnavailable: false
            default: true
            }
        }
    }

    struct UITestingLaunchOptions: Equatable, Sendable {
        let isUITesting: Bool
        let scenario: UITestingScenario?
        let unknownScenarioName: String?
        let smokeVerify: Bool
        let reduceMotion: Bool

        static func parse(arguments: [String]) -> UITestingLaunchOptions {
            let isUITesting = arguments.contains("--uitesting")
            let smokeVerify = arguments.contains("--smoke-verify")
            let reduceMotion = arguments.contains("--reduce-motion")

            var rawScenario: String?
            var index = 0
            while index < arguments.count {
                let arg = arguments[index]
                if arg.hasPrefix("--scenario=") {
                    rawScenario = String(arg.dropFirst("--scenario=".count))
                } else if arg == "--scenario", index + 1 < arguments.count {
                    rawScenario = arguments[index + 1]
                    index += 1
                }
                index += 1
            }

            let resolvedScenario: UITestingScenario?
            let unknownScenarioName: String?
            if let rawScenario, !rawScenario.isEmpty {
                if let parsed = UITestingScenario(rawValue: rawScenario) {
                    resolvedScenario = parsed
                    unknownScenarioName = nil
                } else {
                    resolvedScenario = nil
                    unknownScenarioName = rawScenario
                }
            } else {
                resolvedScenario = isUITesting ? .authenticatedFocus : nil
                unknownScenarioName = nil
            }

            return UITestingLaunchOptions(
                isUITesting: isUITesting,
                scenario: resolvedScenario,
                unknownScenarioName: unknownScenarioName,
                smokeVerify: smokeVerify,
                reduceMotion: reduceMotion
            )
        }
    }
#endif
