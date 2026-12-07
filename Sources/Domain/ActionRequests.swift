/// Requests the user makes against GitHub, shared by the UI, AppCore, and GitHubAPI layers.
/// GitHub's wire encodings (e.g. `"REQUEST_CHANGES"`, `"not_planned"`) live in GitHubAPI.

public enum ReviewEvent: Equatable, Hashable, Sendable {
    case approve
    case requestChanges
    case comment
}

public enum IssueStateReason: Equatable, Hashable, Sendable {
    case completed
    case notPlanned
}

public struct CopilotIssueAssignment: Equatable, Sendable {
    public let targetRepo: String
    public let baseBranch: String?
    public let customInstructions: String?
    public let customAgent: String?
    public let model: String?

    public init(
        targetRepo: String,
        baseBranch: String? = nil,
        customInstructions: String? = nil,
        customAgent: String? = nil,
        model: String? = nil
    ) {
        self.targetRepo = targetRepo
        self.baseBranch = baseBranch
        self.customInstructions = customInstructions
        self.customAgent = customAgent
        self.model = model
    }
}

public struct StartCopilotTaskRequest: Equatable, Sendable {
    public let prompt: String
    public let baseRef: String?
    public let model: String?
    public let customAgent: String?
    public let createPullRequest: Bool

    public init(
        prompt: String,
        baseRef: String? = nil,
        model: String? = nil,
        customAgent: String? = nil,
        createPullRequest: Bool = true
    ) {
        self.prompt = prompt
        self.baseRef = baseRef
        self.model = model
        self.customAgent = customAgent
        self.createPullRequest = createPullRequest
    }
}
