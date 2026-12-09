package import Domain

package struct FramedPromptEnvelope: Equatable, Sendable {
    package let promptID: String
    package let promptVersion: Int
    package let systemInstructions: String
    package let framedUntrustedData: String

    package init(
        promptID: String,
        promptVersion: Int,
        systemInstructions: String,
        framedUntrustedData: String
    ) {
        self.promptID = promptID
        self.promptVersion = promptVersion
        self.systemInstructions = systemInstructions
        self.framedUntrustedData = framedUntrustedData
    }
}

package struct RawProviderResponse<Output: Sendable>: Sendable {
    package let output: Output
    package let modelID: String
    package let durationMilliseconds: Int

    package init(output: Output, modelID: String, durationMilliseconds: Int) {
        self.output = output
        self.modelID = modelID
        self.durationMilliseconds = durationMilliseconds
    }
}

package protocol AIModelProvider: Sendable {
    var tier: AICapabilityTier { get }
    func availability() async -> AIProviderAvailability
    func generateStructured<Output: Decodable & Sendable>(
        envelope: FramedPromptEnvelope,
        outputType: Output.Type,
        timeout: Duration
    ) async throws -> RawProviderResponse<Output>
}
