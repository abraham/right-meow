/// Requests the user makes against GitHub, shared by the UI, AppCore, and GitHubAPI layers.
/// GitHub's wire encodings (e.g. `"REQUEST_CHANGES"`, `"not_planned"`) live in GitHubAPI.

package enum ReviewEvent: Equatable, Hashable, Sendable {
    case approve
    case requestChanges
    case comment
}

package enum IssueStateReason: Equatable, Hashable, Sendable {
    case completed
    case notPlanned
}

package struct CopilotIssueAssignment: Equatable, Sendable {
    package let targetRepo: String
    package let baseBranch: String?
    package let customInstructions: String?
    package let customAgent: String?
    package let model: String?

    package init(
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

package struct StartCopilotTaskRequest: Equatable, Sendable {
    package let prompt: String
    package let baseRef: String?
    package let model: String?
    package let customAgent: String?
    package let createPullRequest: Bool

    package init(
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
