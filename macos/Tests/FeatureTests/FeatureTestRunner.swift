import Foundation
import Testing

/// Discovers and executes all `.feature` files under `<macosRoot>/Features/`, exporting `macos/build/cucumber-report.json`.
@Suite("Cucumber Feature Specifications")
struct FeatureTestRunner {
    static func packageRootURL(from filePath: String = #filePath) -> URL {
        // macos/Tests/FeatureTests/FeatureTestRunner.swift -> 3 levels up = macos/ package root
        URL(fileURLWithPath: filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("All Gherkin features in Features/ execute cleanly")
    func runAllFeatureFiles() async throws {
        let rootURL = Self.packageRootURL()
        let featuresDir = rootURL.appendingPathComponent("Features", isDirectory: true)
        let reportURL = rootURL.appendingPathComponent("build/cucumber-report.json")

        let fm = FileManager.default
        let featureURLs = ((try? fm.contentsOfDirectory(at: featuresDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "feature" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        let features: [GherkinFeature] = try featureURLs.map { url in
            let text = try String(contentsOf: url, encoding: .utf8)
            return try GherkinParser.parse(contents: text, uri: "Features/\(url.lastPathComponent)")
        }

        let registry = StepRegistry()
        AuthSteps.register(into: registry)
        GitHubDataSteps.register(into: registry)
        FocusQueueSteps.register(into: registry)
        ActionSteps.register(into: registry)
        ActivityLogSteps.register(into: registry)

        let runner = CucumberRunner(registry: registry)
        let summary = try await runner.run(features: features, reportOutputURL: reportURL)

        #expect(summary.scenariosRun >= 16, "Expected all 7 .feature files to execute scenarios")
        #expect(summary.failures.isEmpty, "Cucumber failures:\n\(summary.failures.joined(separator: "\n"))")
        #expect(fm.fileExists(atPath: reportURL.path))
    }
}
