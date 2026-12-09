import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage
import Testing

@Suite("Cucumber Feature Runner & Harness Tests")
struct GherkinHarnessTests {
    @Test(
        "GherkinParser parses Feature, Background, tags, Scenario, Scenario Outline Examples, data tables, and doc strings"
    )
    func parserParsesFullGherkinSyntax() throws {
        let gherkin = """
            @smoke @prioritization
            Feature: Sample feature
              As a developer
              I want deterministic parsing

              Background:
                Given I am signed in as "abraham"

              @fast
              Scenario: Basic scenario with doc string and table
                Given a payload:
                  \"\"\"
                  hello world
                  \"\"\"
                When I inspect rows:
                  | key | value |
                  | a   | 1     |
                Then it succeeds

              Scenario Outline: Expanded examples
                Given workspace "<scope>"
                Then count is <count>

                Examples:
                  | scope    | count |
                  | Personal | 3     |
                  | acme-org | 5     |
            """

        let feature = try GherkinParser.parse(contents: gherkin, uri: "Features/sample.feature")
        #expect(feature.name == "Sample feature")
        #expect(feature.tags == ["@smoke", "@prioritization"])
        #expect(feature.backgroundSteps.count == 1)
        #expect(feature.scenarios.count == 3)  // 1 Scenario + 2 expanded Outline examples

        #expect(feature.scenarios[0].tags == ["@smoke", "@prioritization", "@fast"])
        #expect(feature.scenarios[0].steps[0].docString == "hello world")
        #expect(feature.scenarios[0].steps[1].dataTable == [["key", "value"], ["a", "1"]])

        #expect(feature.scenarios[1].steps[0].text == #"workspace "Personal""#)
        #expect(feature.scenarios[1].steps[1].text == "count is 3")
        #expect(feature.scenarios[2].steps[0].text == #"workspace "acme-org""#)
        #expect(feature.scenarios[2].steps[1].text == "count is 5")
    }

    @Test(
        "CucumberRunner executes a full-stack vertical scenario through TestWorld and exports valid Cucumber JSON report"
    )
    func runnerExecutesFullStackScenarioAndWritesReport() async throws {
        let gherkin = """
            @smoke @harness
            Feature: Full-stack TestWorld smoke
              Background:
                Given I am signed in as "abraham"

              Scenario: Copilot waiting session beats PR merge conflict in Personal workspace
                Given "Personal" has an authored PR #418 with a merge conflict
                And "Personal" has a Copilot session "task-1" waiting for user on PR #420
                When I load the "Personal" workspace
                Then the focused task should be PR #420
            """

        let registry = StepRegistry()
        registry.register(#"I am signed in as "([^"]+)""#) { world, match in
            let login = match[0]
            try await world.tokenStore.saveSession(
                AuthSession(
                    accessToken: "cucumber-test-token",
                    user: AuthenticatedUser(login: login),
                    scopes: ["repo", "notifications", "read:org"],
                    createdAt: world.clock.now()
                )
            )
            await world.container.start()
            await world.container.waitForWorkspaceSync()
        }

        registry.register(#""Personal" has an authored PR #(\d+) with a merge conflict"#) { world, match in
            let num = Int(match[0])!
            await world.transport.addAuthoredPRNode(
                FixtureBuilder.graphQLPRNode(
                    owner: "abraham",
                    repo: "right-meow",
                    number: num,
                    title: "Fix conflict",
                    mergeable: "CONFLICTING",
                    mergeStateStatus: "DIRTY"
                )
            )
        }

        registry.register(#""Personal" has a Copilot session "([^"]+)" waiting for user on PR #(\d+)"#) {
            world, match in
            let id = match[0]
            let prNum = Int(match[1])!
            let json = FixtureBuilder.copilotTasksEnvelopeJSON(tasks: [
                FixtureBuilder.copilotTaskJSON(
                    id: id,
                    owner: "abraham",
                    repo: "right-meow",
                    name: "Copilot task",
                    state: "waiting_for_user",
                    linkedPRNumber: prNum
                )
            ])
            await world.transport.setCopilotTasksResponse(HTTPResponse(statusCode: 200, body: Data(json.utf8)))
        }

        registry.register(#"I load the "Personal" workspace"#) { world, _ in
            await world.container.handle(.selectWorkspace(.personal(ownerLogin: "abraham")))
            await world.container.waitForWorkspaceSync()
        }

        registry.register(#"the focused task should be PR #(\d+)"#) { world, match in
            let expected = Int(match[0])!
            let snap = await world.container.snapshot()
            guard case .success(let queue, _) = snap.workspace.loadState else {
                throw StepError.assertionFailed("Expected .success loadState, got \(snap.workspace.loadState)")
            }
            guard queue.focusedTask?.item.number == expected else {
                throw StepError.assertionFailed(
                    "Expected PR #\(expected), got \(String(describing: queue.focusedTask?.item.number))")
            }
        }

        let feature = try GherkinParser.parse(contents: gherkin, uri: "Features/harness-smoke.feature")
        let reportURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cucumber-harness-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: reportURL) }

        let runner = CucumberRunner(registry: registry)
        let summary = try await runner.run(features: [feature], reportOutputURL: reportURL)

        #expect(summary.isAllPassed)
        #expect(summary.scenariosRun == 1)
        #expect(summary.scenariosPassed == 1)

        // Verify emitted Cucumber JSON report is valid JSON containing expected feature & step statuses.
        let reportData = try Data(contentsOf: reportURL)
        let parsedJSON = try JSONSerialization.jsonObject(with: reportData) as? [[String: Any]]
        #expect(parsedJSON?.count == 1)
        #expect(parsedJSON?.first?["name"] as? String == "Full-stack TestWorld smoke")
    }
}
