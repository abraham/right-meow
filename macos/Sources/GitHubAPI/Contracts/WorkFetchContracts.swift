package import Domain
package import Foundation

// MARK: - Discover → hydrate work fetching (docs/github-fetch-redesign.md §3)

/// An issue or PR found by a discovery search: identity fields only, plus the sources that search contributes.
package struct DiscoveredWorkNode: Equatable, Sendable {
    package let canonicalID: TaskCanonicalID
    package let nodeID: String
    package let repoOwner: String
    package let repoName: String
    package let kind: TaskKind
    package let number: Int
    package let isOpen: Bool
    package let isDraft: Bool
    package let updatedAt: Date
    package let sources: Set<TaskSource>

    package init(
        canonicalID: TaskCanonicalID,
        nodeID: String,
        repoOwner: String,
        repoName: String,
        kind: TaskKind,
        number: Int,
        isOpen: Bool,
        isDraft: Bool,
        updatedAt: Date,
        sources: Set<TaskSource>
    ) {
        self.canonicalID = canonicalID
        self.nodeID = nodeID
        self.repoOwner = repoOwner
        self.repoName = repoName
        self.kind = kind
        self.number = number
        self.isOpen = isOpen
        self.isDraft = isDraft
        self.updatedAt = updatedAt
        self.sources = sources
    }
}

/// Result of one discovery pass. A search that failed has no entry in `nodesBySlice`, so its cached membership is
/// kept; its error is in `partialErrors`.
package struct WorkDiscovery: Equatable, Sendable {
    package let nodesBySlice: [WorkSearchSlice: [DiscoveredWorkNode]]
    package let isTruncatedBySlice: [WorkSearchSlice: Bool]
    package let partialErrors: [GitHubAPIError]

    package init(
        nodesBySlice: [WorkSearchSlice: [DiscoveredWorkNode]],
        isTruncatedBySlice: [WorkSearchSlice: Bool] = [:],
        partialErrors: [GitHubAPIError] = []
    ) {
        self.nodesBySlice = nodesBySlice
        self.isTruncatedBySlice = isTruncatedBySlice
        self.partialErrors = partialErrors
    }
}

/// One node to hydrate: which tiers to fetch, and the slices it belongs to (which decide the fields per tier).
package struct WorkHydrationRequest: Equatable, Sendable {
    package let canonicalID: TaskCanonicalID
    package let nodeID: String
    package let kind: TaskKind
    package let slices: Set<WorkSearchSlice>
    package let tiers: Set<FieldTier>

    package init(
        canonicalID: TaskCanonicalID,
        nodeID: String,
        kind: TaskKind,
        slices: Set<WorkSearchSlice>,
        tiers: Set<FieldTier>
    ) {
        self.canonicalID = canonicalID
        self.nodeID = nodeID
        self.kind = kind
        self.slices = slices
        self.tiers = tiers
    }
}

/// Hydrated items from one `nodes(ids:)` batch. Items carry no sources (membership owns them); only `tiers`' fields
/// are meaningful, and `nodeIDs` maps each item to its GraphQL node ID.
package struct WorkHydrationBatch: Equatable, Sendable {
    package let items: [TaskItem]
    package let tiers: Set<FieldTier>
    package let nodeIDs: [TaskCanonicalID: String]
    /// Requests not yet hydrated when this batch landed (0 for the last one).
    package let remainingRequestCount: Int

    package init(
        items: [TaskItem],
        tiers: Set<FieldTier>,
        nodeIDs: [TaskCanonicalID: String],
        remainingRequestCount: Int = 0
    ) {
        self.items = items
        self.tiers = tiers
        self.nodeIDs = nodeIDs
        self.remainingRequestCount = remainingRequestCount
    }
}

package struct WorkHydrationResult: Equatable, Sendable {
    package let hydratedCount: Int
    package let requestCount: Int
    /// Batches that still failed after splitting; their nodes keep their cached fields until the next sync.
    package let partialErrors: [GitHubAPIError]

    package init(hydratedCount: Int = 0, requestCount: Int = 0, partialErrors: [GitHubAPIError] = []) {
        self.hydratedCount = hydratedCount
        self.requestCount = requestCount
        self.partialErrors = partialErrors
    }
}
