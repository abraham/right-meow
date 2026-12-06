public import Domain

public struct FramedPromptEnvelope: Equatable, Sendable {
    public let promptID: String
    public let promptVersion: Int
    public let systemInstructions: String
    public let framedUntrustedData: String

    public init(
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

public struct RawProviderResponse<Output: Sendable>: Sendable {
    public let output: Output
    public let modelID: String
    public let durationMilliseconds: Int

    public init(output: Output, modelID: String, durationMilliseconds: Int) {
        self.output = output
        self.modelID = modelID
        self.durationMilliseconds = durationMilliseconds
    }
}

public protocol AIModelProvider: Sendable {
    var tier: AICapabilityTier { get }
    func availability() async -> AIProviderAvailability
    func generateStructured<Output: Decodable & Sendable>(
        envelope: FramedPromptEnvelope,
        outputType: Output.Type,
        timeout: Duration
    ) async throws -> RawProviderResponse<Output>
}
