package import Foundation

package enum AICapabilityTier: String, Codable, Equatable, Sendable {
    case onDeviceSimple
    case remoteComplex
}

package enum AIProviderAvailability: Equatable, Sendable {
    case available(modelID: String)
    case disabledByUser
    case unsupportedHardwareOrOS(reason: String)
    case modelAssetsDownloading(progress: Double?)
    case missingAuthentication
    case circuitOpen(retryAfter: Date)
    case unavailable(reason: String)
}

package struct AIValidationFailure: Error, Equatable, Sendable {
    package let reason: String

    package init(reason: String) {
        self.reason = reason
    }
}

package enum AIRejectionReason: Equatable, Sendable {
    case inputBudgetExceeded
    case privacyPolicyDenied
    case validationFailed(String)
}

package enum AIExecutionError: Error, Equatable, Sendable {
    case timedOut
    case cancelled
    case providerError(String)
}

package struct AIExecutionMetadata: Equatable, Sendable {
    package let tier: AICapabilityTier
    package let modelID: String
    package let durationMilliseconds: Int
    package let wasCached: Bool

    package init(
        tier: AICapabilityTier,
        modelID: String,
        durationMilliseconds: Int,
        wasCached: Bool
    ) {
        self.tier = tier
        self.modelID = modelID
        self.durationMilliseconds = durationMilliseconds
        self.wasCached = wasCached
    }
}

package struct AIInferenceRequest<Output: Decodable & Sendable>: Sendable {
    package let requestID: UUID
    package let promptID: String
    package let promptVersion: Int
    package let requestedTier: AICapabilityTier
    package let allowTierDowngrade: Bool
    package let workspaceScope: WorkspaceScope
    package let containsPrivateRepoData: Bool
    package let systemInstructions: String
    package let untrustedPayload: [String: String]
    package let timeout: Duration
    package let cacheTTL: TimeInterval?
    package let validateOutput: @Sendable (Output) -> Result<Output, AIValidationFailure>

    package init(
        requestID: UUID = UUID(),
        promptID: String,
        promptVersion: Int,
        requestedTier: AICapabilityTier,
        allowTierDowngrade: Bool = false,
        workspaceScope: WorkspaceScope,
        containsPrivateRepoData: Bool,
        systemInstructions: String,
        untrustedPayload: [String: String],
        timeout: Duration = .milliseconds(400),
        cacheTTL: TimeInterval? = 300,
        validateOutput: @escaping @Sendable (Output) -> Result<Output, AIValidationFailure>
    ) {
        self.requestID = requestID
        self.promptID = promptID
        self.promptVersion = promptVersion
        self.requestedTier = requestedTier
        self.allowTierDowngrade = allowTierDowngrade
        self.workspaceScope = workspaceScope
        self.containsPrivateRepoData = containsPrivateRepoData
        self.systemInstructions = systemInstructions
        self.untrustedPayload = untrustedPayload
        self.timeout = timeout
        self.cacheTTL = cacheTTL
        self.validateOutput = validateOutput
    }
}

package enum AIExecutionOutcome<Output: Sendable>: Sendable {
    case succeeded(Output, metadata: AIExecutionMetadata)
    case cached(Output, metadata: AIExecutionMetadata)
    case unavailable(AIProviderAvailability)
    case rejected(AIRejectionReason)
    case failed(AIExecutionError)
}

package protocol AIPipelineExecuting: Sendable {
    func execute<Output: Decodable & Sendable>(
        _ request: AIInferenceRequest<Output>
    ) async -> AIExecutionOutcome<Output>
}
