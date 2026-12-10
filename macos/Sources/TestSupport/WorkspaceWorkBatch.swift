package import Domain
package import GitHubAPI

/// What GitHub returns for a workspace's work searches, by slice, with full items. `StubGitHubSyncClient` serves
/// discovery and hydration from it, and API tests group discover → hydrate results into it.
package struct WorkspaceWorkBatch: Equatable, Sendable {
    package let authoredPRs: [TaskItem]
    package let assignedPRs: [TaskItem]
    package let reviewRequestedPRs: [TaskItem]
    package let assignedIssues: [TaskItem]
    package let mentionedItems: [TaskItem]
    package let namespaceItems: [TaskItem]
    package let isTruncatedBySource: [WorkSearchSlice: Bool]
    package let partialErrors: [GitHubAPIError]

    package var allItems: [TaskItem] {
        authoredPRs + assignedPRs + reviewRequestedPRs + assignedIssues + mentionedItems + namespaceItems
    }

    package init(
        authoredPRs: [TaskItem] = [],
        assignedPRs: [TaskItem] = [],
        reviewRequestedPRs: [TaskItem] = [],
        assignedIssues: [TaskItem] = [],
        mentionedItems: [TaskItem] = [],
        namespaceItems: [TaskItem] = [],
        isTruncatedBySource: [WorkSearchSlice: Bool] = [:],
        partialErrors: [GitHubAPIError] = []
    ) {
        self.authoredPRs = authoredPRs
        self.assignedPRs = assignedPRs
        self.reviewRequestedPRs = reviewRequestedPRs
        self.assignedIssues = assignedIssues
        self.mentionedItems = mentionedItems
        self.namespaceItems = namespaceItems
        self.isTruncatedBySource = isTruncatedBySource
        self.partialErrors = partialErrors
    }
}
