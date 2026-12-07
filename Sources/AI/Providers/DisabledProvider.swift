package import Domain

/// Default v1 no-op provider; returns `.disabledByUser` with zero I/O or model cost.
package struct DisabledAIProvider: AIModelProvider {
    package let tier: AICapabilityTier

    package init(tier: AICapabilityTier = .onDeviceSimple) {
        self.tier = tier
    }

    package func availability() async -> AIProviderAvailability {
        assertNotMainThread()
        return .disabledByUser
    }

    package func generateStructured<Output: Decodable & Sendable>(
        envelope: FramedPromptEnvelope,
        outputType: Output.Type,
        timeout: Duration
    ) async throws -> RawProviderResponse<Output> {
        assertNotMainThread()
        throw AIExecutionError.providerError("AI provider is disabled.")
    }
}

/// Default v1 pipeline that immediately short-circuits to `.unavailable(.disabledByUser)`.
package struct DisabledAIPipeline: AIPipelineExecuting {
    package init() {}

    package func execute<Output: Decodable & Sendable>(
        _ request: AIInferenceRequest<Output>
    ) async -> AIExecutionOutcome<Output> {
        assertNotMainThread()
        return .unavailable(.disabledByUser)
    }
}
