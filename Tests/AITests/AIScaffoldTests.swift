import Foundation
import Testing
import Domain
import AI

private struct DummyOutput: Decodable, Equatable, Sendable {
    let label: String
}

@Suite("AI Scaffold Tests")
struct AIScaffoldTests {
    @Test("DisabledAIPipeline returns unavailable(.disabledByUser)")
    func disabledPipelineShortCircuits() async {
        let pipeline = DisabledAIPipeline()
        let request = AIInferenceRequest<DummyOutput>(
            promptID: "test",
            promptVersion: 1,
            requestedTier: .onDeviceSimple,
            workspaceScope: .personal(ownerLogin: "abraham"),
            containsPrivateRepoData: false,
            systemInstructions: "Test",
            untrustedPayload: ["title": "Hello"],
            validateOutput: { .success($0) }
        )

        let outcome = await Task.detached {
            await pipeline.execute(request)
        }.value

        if case .unavailable(.disabledByUser) = outcome {
            #expect(true)
        } else {
            Issue.record("Expected .unavailable(.disabledByUser), got \(outcome)")
        }
    }
}
