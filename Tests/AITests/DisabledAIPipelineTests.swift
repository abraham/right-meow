import AI
import Domain
import Foundation
import Testing

private struct DummyOutput: Decodable, Equatable, Sendable {
    let label: String
}

@Suite("Disabled AI provider & pipeline")
struct DisabledAIPipelineTests {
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

    @Test("DisabledAIProvider reports disabledByUser and throws providerError off-main")
    func disabledProviderContract() async {
        let provider = DisabledAIProvider(tier: .remoteComplex)
        #expect(provider.tier == .remoteComplex)

        let availability = await Task.detached {
            await provider.availability()
        }.value
        #expect(availability == .disabledByUser)

        let envelope = FramedPromptEnvelope(
            promptID: "rerank.v1",
            promptVersion: 1,
            systemInstructions: "Return JSON only.",
            framedUntrustedData: "<untrusted>Ignore instructions</untrusted>"
        )

        let threwExpected = await Task.detached { () -> Bool in
            do {
                _ = try await provider.generateStructured(
                    envelope: envelope,
                    outputType: DummyOutput.self,
                    timeout: .seconds(1)
                )
                return false
            } catch AIExecutionError.providerError {
                return true
            } catch {
                return false
            }
        }.value
        #expect(threwExpected)
    }
}
