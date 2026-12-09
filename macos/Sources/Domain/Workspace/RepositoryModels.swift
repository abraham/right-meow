package import Foundation

package struct RepositorySummary: Identifiable, Equatable, Hashable, Sendable {
    package var id: String { fullName.lowercased() }
    package let owner: String
    package let name: String
    package let defaultBranch: String?
    package let isPrivate: Bool
    package let pushedAt: Date?

    package var fullName: String { "\(owner)/\(name)" }

    package init(
        owner: String,
        name: String,
        defaultBranch: String? = nil,
        isPrivate: Bool = false,
        pushedAt: Date? = nil
    ) {
        self.owner = owner
        self.name = name
        self.defaultBranch = defaultBranch
        self.isPrivate = isPrivate
        self.pushedAt = pushedAt
    }
}

package struct RepoCapability: Equatable, Sendable {
    package let repoFullName: String
    package let copilotAvailable: Bool
    package let copilotBotGlobalID: String?
    package let defaultBranch: String?
    package let customAgents: [String]
    package let branches: [String]

    package init(
        repoFullName: String,
        copilotAvailable: Bool,
        copilotBotGlobalID: String? = nil,
        defaultBranch: String? = nil,
        customAgents: [String] = [],
        branches: [String] = []
    ) {
        self.repoFullName = repoFullName
        self.copilotAvailable = copilotAvailable
        self.copilotBotGlobalID = copilotBotGlobalID
        self.defaultBranch = defaultBranch
        self.customAgents = customAgents
        self.branches = branches
    }
}
