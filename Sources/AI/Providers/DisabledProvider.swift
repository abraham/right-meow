public import Domain

/// Default v1 no-op provider; returns `.disabledByUser` with zero I/O or model cost.
public struct DisabledAIProvider: AIModelProvider {
    public let tier: AICapabilityTier

    public init(tier: AICapabilityTier = .onDeviceSimple) {
        self.tier = tier
    }

    public func availability() async -> AIProviderAvailability {
        assertNotMainThread()
        return .disabledByUser
    }

    public func generateStructured<Output: Decodable & Sendable>(
        envelope: FramedPromptEnvelope,
        outputType: Output.Type,
        timeout: Duration
    ) async throws -> RawProviderResponse<Output> {
        assertNotMainThread()
        throw AIExecutionError.providerError("AI provider is disabled.")
    }
}

/// Default v1 pipeline that immediately short-circuits to `.unavailable(.disabledByUser)`.
public struct DisabledAIPipeline: AIPipelineExecuting {
    public init() {}

    public func execute<Output: Decodable & Sendable>(
        _ request: AIInferenceRequest<Output>
    ) async -> AIExecutionOutcome<Output> {
        assertNotMainThread()
        return .unavailable(.disabledByUser)
    }
}
