public import Foundation

public enum AICapabilityTier: String, Codable, Equatable, Sendable {
    case onDeviceSimple
    case remoteComplex
}

public enum AIProviderAvailability: Equatable, Sendable {
    case available(modelID: String)
    case disabledByUser
    case unsupportedHardwareOrOS(reason: String)
    case modelAssetsDownloading(progress: Double?)
    case missingAuthentication
    case circuitOpen(retryAfter: Date)
    case unavailable(reason: String)
}

public struct AIValidationFailure: Error, Equatable, Sendable {
    public let reason: String

    public init(reason: String) {
        self.reason = reason
    }
}

public enum AIRejectionReason: Equatable, Sendable {
    case inputBudgetExceeded
    case privacyPolicyDenied
    case validationFailed(String)
}

public enum AIExecutionError: Error, Equatable, Sendable {
    case timedOut
    case cancelled
    case providerError(String)
}

public struct AIExecutionMetadata: Equatable, Sendable {
    public let tier: AICapabilityTier
    public let modelID: String
    public let durationMilliseconds: Int
    public let wasCached: Bool

    public init(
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

public struct AIInferenceRequest<Output: Decodable & Sendable>: Sendable {
    public let requestID: UUID
    public let promptID: String
    public let promptVersion: Int
    public let requestedTier: AICapabilityTier
    public let allowTierDowngrade: Bool
    public let workspaceScope: WorkspaceScope
    public let containsPrivateRepoData: Bool
    public let systemInstructions: String
    public let untrustedPayload: [String: String]
    public let timeout: Duration
    public let cacheTTL: TimeInterval?
    public let validateOutput: @Sendable (Output) -> Result<Output, AIValidationFailure>

    public init(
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

public enum AIExecutionOutcome<Output: Sendable>: Sendable {
    case succeeded(Output, metadata: AIExecutionMetadata)
    case cached(Output, metadata: AIExecutionMetadata)
    case unavailable(AIProviderAvailability)
    case rejected(AIRejectionReason)
    case failed(AIExecutionError)
}

public protocol AIPipelineExecuting: Sendable {
    func execute<Output: Decodable & Sendable>(
        _ request: AIInferenceRequest<Output>
    ) async -> AIExecutionOutcome<Output>
}
