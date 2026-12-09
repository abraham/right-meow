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

package enum MergeMethod: Equatable, Hashable, CaseIterable, Sendable {
    case merge
    case squash
    case rebase
}

/// What the merge confirmation needs from GitHub: the methods the repository allows, the viewer's default among
/// them, and the head commit the user is confirming (GitHub rejects the merge if the PR changed meanwhile).
package struct PullRequestMergeOptions: Equatable, Sendable {
    package let allowedMethods: [MergeMethod]
    package let defaultMethod: MergeMethod
    package let headSHA: String

    package init(allowedMethods: [MergeMethod], defaultMethod: MergeMethod, headSHA: String) {
        self.allowedMethods = allowedMethods
        self.defaultMethod = defaultMethod
        self.headSHA = headSHA
    }
}

/// GitHub Actions workflow runs on a PR's head commit waiting for maintainer approval to run CI.
package struct PullRequestPendingWorkflows: Equatable, Sendable {
    package let isCrossRepository: Bool
    package let headSHA: String
    package let runIDs: [Int]

    package init(isCrossRepository: Bool, headSHA: String, runIDs: [Int]) {
        self.isCrossRepository = isCrossRepository
        self.headSHA = headSHA
        self.runIDs = runIDs
    }
}
