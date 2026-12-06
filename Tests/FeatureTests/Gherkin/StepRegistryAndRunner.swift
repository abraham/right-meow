public import Foundation

public struct StepMatch: Sendable {
    public let groups: [String]
    public let step: GherkinStep

    public subscript(_ index: Int) -> String {
        groups[index]
    }
}

public enum StepError: Error, CustomStringConvertible, Sendable {
    case undefinedStep(String)
    case assertionFailed(String)

    public var description: String {
        switch self {
        case .undefinedStep(let text): "Undefined Cucumber step: \(text)"
        case .assertionFailed(let message): message
        }
    }
}

/// Regex step definition registry dispatching Gherkin steps against an isolated `TestWorld`.
public final class StepRegistry: @unchecked Sendable {
    public typealias Handler = @Sendable (TestWorld, StepMatch) async throws -> Void

    private struct Definition {
        let pattern: String
        let regex: NSRegularExpression
        let handler: Handler
    }

    private var definitions: [Definition] = []

    public init() {}

    public func register(_ pattern: String, handler: @escaping Handler) {
        let anchored = pattern.hasPrefix("^") ? pattern : "^\(pattern)$"
        let regex = try! NSRegularExpression(pattern: anchored, options: [])
        definitions.append(Definition(pattern: anchored, regex: regex, handler: handler))
    }

    public func match(step: GherkinStep) -> (Handler, StepMatch)? {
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

public struct CucumberFeatureReport: Encodable, Sendable {
    public struct TagReport: Encodable, Sendable {
        public let name: String
    }

    public struct StepResultReport: Encodable, Sendable {
        public let status: String
        public let duration: Int64
        public let errorMessage: String?

        enum CodingKeys: String, CodingKey {
            case status, duration
            case errorMessage = "error_message"
        }
    }

    public struct StepReport: Encodable, Sendable {
        public let keyword: String
        public let name: String
        public let line: Int
        public let result: StepResultReport
    }

    public struct ElementReport: Encodable, Sendable {
        public let id: String
        public let name: String
        public let type: String
        public let keyword: String
        public let line: Int
        public let tags: [TagReport]
        public let steps: [StepReport]
    }

    public let uri: String
    public let id: String
    public let keyword: String
    public let name: String
    public let line: Int
    public let tags: [TagReport]
    public let elements: [ElementReport]
}

public struct CucumberRunSummary: Sendable {
    public let reports: [CucumberFeatureReport]
    public let scenariosRun: Int
    public let scenariosPassed: Int
    public let failures: [String]

    public var isAllPassed: Bool { failures.isEmpty }
}

/// Executes parsed Gherkin features against fresh per-scenario `TestWorld` instances and exports Cucumber JSON.
public struct CucumberRunner: Sendable {
    private let registry: StepRegistry
    private let excludeTags: Set<String>

    public init(registry: StepRegistry, excludeTags: Set<String> = ["@wip"]) {
        self.registry = registry
        self.excludeTags = excludeTags
    }

    public func run(features: [GherkinFeature], reportOutputURL: URL? = nil) async throws -> CucumberRunSummary {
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
                                result: CucumberFeatureReport.StepResultReport(status: "skipped", duration: 0, errorMessage: nil)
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
                                result: CucumberFeatureReport.StepResultReport(status: "undefined", duration: 0, errorMessage: message)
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
                                result: CucumberFeatureReport.StepResultReport(status: "passed", duration: nanos, errorMessage: nil)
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
                                result: CucumberFeatureReport.StepResultReport(status: "failed", duration: nanos, errorMessage: "\(error)")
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
