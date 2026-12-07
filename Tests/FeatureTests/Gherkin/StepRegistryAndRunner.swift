package import Foundation

package struct StepMatch: Sendable {
    package let groups: [String]
    package let step: GherkinStep

    package subscript(_ index: Int) -> String {
        groups[index]
    }
}

package enum StepError: Error, CustomStringConvertible, Sendable {
    case undefinedStep(String)
    case assertionFailed(String)

    package var description: String {
        switch self {
        case .undefinedStep(let text): "Undefined Cucumber step: \(text)"
        case .assertionFailed(let message): message
        }
    }
}

/// Regex step definition registry dispatching Gherkin steps against an isolated `TestWorld`.
package final class StepRegistry: @unchecked Sendable {
    package typealias Handler = @Sendable (TestWorld, StepMatch) async throws -> Void

    private struct Definition {
        let pattern: String
        let regex: NSRegularExpression
        let handler: Handler
    }

    private var definitions: [Definition] = []

    package init() {}

    package func register(_ pattern: String, handler: @escaping Handler) {
        let anchored = pattern.hasPrefix("^") ? pattern : "^\(pattern)$"
        let regex = try! NSRegularExpression(pattern: anchored, options: [])
        definitions.append(Definition(pattern: anchored, regex: regex, handler: handler))
    }

    package func match(step: GherkinStep) -> (Handler, StepMatch)? {
        let range = NSRange(step.text.startIndex..<step.text.endIndex, in: step.text)
        for def in definitions {
            guard let match = def.regex.firstMatch(in: step.text, options: [], range: range) else {
                continue
            }
            var groups: [String] = []
            for idx in 1..<match.numberOfRanges {
                if let swiftRange = Range(match.range(at: idx), in: step.text) {
                    groups.append(String(step.text[swiftRange]))
                } else {
                    groups.append("")
                }
            }
            return (def.handler, StepMatch(groups: groups, step: step))
        }
        return nil
    }
}

// MARK: - Standard Cucumber JSON Report DTOs

package struct CucumberFeatureReport: Encodable, Sendable {
    package struct TagReport: Encodable, Sendable {
        package let name: String
    }

    package struct StepResultReport: Encodable, Sendable {
        package let status: String
        package let duration: Int64
        package let errorMessage: String?

        enum CodingKeys: String, CodingKey {
            case status, duration
            case errorMessage = "error_message"
        }
    }

    package struct StepReport: Encodable, Sendable {
        package let keyword: String
        package let name: String
        package let line: Int
        package let result: StepResultReport
    }

    package struct ElementReport: Encodable, Sendable {
        package let id: String
        package let name: String
        package let type: String
        package let keyword: String
        package let line: Int
        package let tags: [TagReport]
        package let steps: [StepReport]
    }

    package let uri: String
    package let id: String
    package let keyword: String
    package let name: String
    package let line: Int
    package let tags: [TagReport]
    package let elements: [ElementReport]
}

package struct CucumberRunSummary: Sendable {
    package let reports: [CucumberFeatureReport]
    package let scenariosRun: Int
    package let scenariosPassed: Int
    package let failures: [String]

    package var isAllPassed: Bool { failures.isEmpty }
}

/// Executes parsed Gherkin features against fresh per-scenario `TestWorld` instances and exports Cucumber JSON.
package struct CucumberRunner: Sendable {
    private let registry: StepRegistry
    private let excludeTags: Set<String>

    package init(registry: StepRegistry, excludeTags: Set<String> = ["@wip"]) {
        self.registry = registry
        self.excludeTags = excludeTags
    }

    package func run(features: [GherkinFeature], reportOutputURL: URL? = nil) async throws -> CucumberRunSummary {
        var reports: [CucumberFeatureReport] = []
        var totalRun = 0
        var totalPassed = 0
        var failures: [String] = []

        for feature in features {
            var elements: [CucumberFeatureReport.ElementReport] = []

            for scenario in feature.scenarios {
                if !excludeTags.isDisjoint(with: Set(scenario.tags)) {
                    continue
                }
                totalRun += 1
                let world = try await TestWorld.create()
                let allSteps = feature.backgroundSteps + scenario.steps
                var stepReports: [CucumberFeatureReport.StepReport] = []
                var scenarioFailed = false

                for step in allSteps {
                    if scenarioFailed {
                        stepReports.append(
                            CucumberFeatureReport.StepReport(
                                keyword: "\(step.keyword) ",
                                name: step.text,
                                line: step.line,
                                result: CucumberFeatureReport.StepResultReport(
                                    status: "skipped", duration: 0, errorMessage: nil)
                            )
                        )
                        continue
                    }

                    let start = ContinuousClock.now
                    guard let (handler, match) = registry.match(step: step) else {
                        scenarioFailed = true
                        let message = "Undefined step at \(feature.uri):\(step.line): \(step.keyword) \(step.text)"
                        failures.append(message)
                        stepReports.append(
                            CucumberFeatureReport.StepReport(
                                keyword: "\(step.keyword) ",
                                name: step.text,
                                line: step.line,
                                result: CucumberFeatureReport.StepResultReport(
                                    status: "undefined", duration: 0, errorMessage: message)
                            )
                        )
                        continue
                    }

                    do {
                        try await handler(world, match)
                        let nanos = Self.elapsedNanoseconds(since: start)
                        stepReports.append(
                            CucumberFeatureReport.StepReport(
                                keyword: "\(step.keyword) ",
                                name: step.text,
                                line: step.line,
                                result: CucumberFeatureReport.StepResultReport(
                                    status: "passed", duration: nanos, errorMessage: nil)
                            )
                        )
                    } catch {
                        scenarioFailed = true
                        let nanos = Self.elapsedNanoseconds(since: start)
                        let msg = "\(feature.uri):\(step.line) [\(scenario.name)] -> \(error)"
                        failures.append(msg)
                        stepReports.append(
                            CucumberFeatureReport.StepReport(
                                keyword: "\(step.keyword) ",
                                name: step.text,
                                line: step.line,
                                result: CucumberFeatureReport.StepResultReport(
                                    status: "failed", duration: nanos, errorMessage: "\(error)")
                            )
                        )
                    }
                }

                await world.tearDown()

                if !scenarioFailed {
                    totalPassed += 1
                }

                let slug = scenario.name.lowercased().replacingOccurrences(of: " ", with: "-")
                elements.append(
                    CucumberFeatureReport.ElementReport(
                        id: "\(feature.uri);\(slug)",
                        name: scenario.name,
                        type: "scenario",
                        keyword: "Scenario",
                        line: scenario.line,
                        tags: scenario.tags.map { .init(name: $0) },
                        steps: stepReports
                    )
                )
            }

            reports.append(
                CucumberFeatureReport(
                    uri: feature.uri,
                    id: feature.name.lowercased().replacingOccurrences(of: " ", with: "-"),
                    keyword: "Feature",
                    name: feature.name,
                    line: feature.line,
                    tags: feature.tags.map { .init(name: $0) },
                    elements: elements
                )
            )
        }

        if let outputURL = reportOutputURL {
            let dir = outputURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(reports)
            try data.write(to: outputURL, options: .atomic)
        }

        return CucumberRunSummary(
            reports: reports,
            scenariosRun: totalRun,
            scenariosPassed: totalPassed,
            failures: failures
        )
    }

    private static func elapsedNanoseconds(since start: ContinuousClock.Instant) -> Int64 {
        let dur = start.duration(to: .now)
        return dur.components.seconds * 1_000_000_000 + dur.components.attoseconds / 1_000_000_000
    }
}
