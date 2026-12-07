import AppCore
import Domain
import Foundation
import GitHubAPI

enum ActivityLogSteps {
    private static let syntheticSecret = "gho" + "_cucumbersecret1234567890"

    static func register(into registry: StepRegistry) {
        registry.register(#"I record a traced API call "([^"]+)" with status (\d+)(?: error "([^"]+)")?"#) {
            world, match in
            let op = match[0]
            let status = Int(match[1])!
            let err = match[2].isEmpty ? nil : match[2]
            await world.container.recordAPITrace(
                APITraceEvent(
                    timestamp: world.clock.now(),
                    method: "GET",
                    operation: op,
                    statusCode: status,
                    durationMilliseconds: 120,
                    errorSummary: err
                )
            )
        }

        registry.register(#"I toggle the Activity Log sidebar"#) { world, _ in
            await world.container.handle(.toggleSidebar)
        }

        registry.register(#"I filter the Activity Log to "([^"]+)""#) { world, match in
            guard let filter = ActivityFilter(rawValue: match[0]) else {
                throw StepError.assertionFailed("Unknown ActivityFilter: \(match[0])")
            }
            await world.container.handle(.selectActivityFilter(filter))
        }

        registry.register(#"an activity entry is logged containing a synthetic secret token"#) { world, _ in
            await world.userDB.append(
                ActivityEntry(
                    timestamp: world.clock.now(),
                    category: .api,
                    summary: "Request with \(syntheticSecret)",
                    endpointOrAction: "GET /user",
                    httpStatus: 200,
                    outcome: .ok,
                    redactedDetails: "token=\(syntheticSecret)"
                )
            )
            // Refresh sidebar entries after direct append.
            await world.container.handle(.selectActivityFilter(.all))
        }

        registry.register(#"I copy the Activity Log"#) { world, _ in
            await world.container.handle(.copyActivityLog)
        }

        registry.register(#"I clear the Activity Log"#) { world, _ in
            await world.container.handle(.clearActivityLog)
        }

        registry.register(#"the Activity Log sidebar should be visible with at least (\d+) entries"#) { world, match in
            let minCount = Int(match[0])!
            let activity = await world.container.snapshot().activity
            guard activity.isVisible, activity.entries.count >= minCount else {
                throw StepError.assertionFailed(
                    "Expected visible Activity Log with >= \(minCount) entries, got visible=\(activity.isVisible), count=\(activity.entries.count)"
                )
            }
        }

        registry.register(#"all visible Activity Log entries should be warnings or errors"#) { world, _ in
            let entries = await world.container.snapshot().activity.entries
            guard !entries.isEmpty, entries.allSatisfy({ $0.outcome == .warning || $0.outcome == .error }) else {
                throw StepError.assertionFailed(
                    "Expected non-empty warning/error entries, got \(entries.map(\.outcome))")
            }
        }

        registry.register(#"the clipboard should contain "\[REDACTED\]" and not the raw secret"#) { world, _ in
            let copied = await world.systemIO.copiedStrings.last ?? ""
            guard copied.contains("[REDACTED]"), !copied.contains(syntheticSecret) else {
                throw StepError.assertionFailed("Clipboard did not redact secret properly: \(copied)")
            }
        }

        registry.register(#"the Activity Log should have (\d+) entries"#) { world, match in
            let expected = Int(match[0])!
            let activity = await world.container.snapshot().activity
            guard activity.entries.count == expected && activity.totalEntryCount == expected else {
                throw StepError.assertionFailed(
                    "Expected \(expected) entries, got \(activity.entries.count) (total=\(activity.totalEntryCount))")
            }
        }
    }
}
