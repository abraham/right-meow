package import Domain
package import Foundation

/// Identity-tier fields for one issue or PR, as returned by discovery searches.
package struct NodeIdentity: Equatable, Sendable {
    package let canonicalID: TaskCanonicalID
    /// GitHub GraphQL node ID, used to hydrate the node with `nodes(ids:)`.
    package let nodeID: String?
    package let repoOwner: String
    package let repoName: String
    package let kind: TaskKind
    package let number: Int?
    package let isOpen: Bool
    package let isDraft: Bool
    package let updatedAt: Date

    package init(
        canonicalID: TaskCanonicalID,
        nodeID: String?,
        repoOwner: String,
        repoName: String,
        kind: TaskKind,
        number: Int?,
        isOpen: Bool,
        isDraft: Bool,
        updatedAt: Date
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
    }
}

/// A node found by one discovery search, with that search's slice-specific sources (e.g. team review slugs).
package struct NodeMembership: Equatable, Sendable {
    package let identity: NodeIdentity
    package let sources: Set<TaskSource>

    package init(identity: NodeIdentity, sources: Set<TaskSource>) {
        self.identity = identity
        self.sources = sources
    }
}

/// What the cache holds for a node, so the hydration planner can decide which tiers to fetch.
package struct NodeFetchState: Equatable, Sendable {
    /// Latest `updatedAt` seen by discovery or hydration.
    package let updatedAt: Date
    /// `updatedAt` the cached content tier was fetched at; content is stale when `updatedAt` has moved past it.
    package let contentUpdatedAt: Date?
    package let fetchedAt: [FieldTier: Date]
    /// GraphQL node ID for `nodes(ids:)` hydration (nil for rows written before discovery stored one).
    package let nodeID: String?
    /// Cached CI rollup is pending, so the volatile tier refreshes sooner for the viewer's own PRs.
    package let isChecksPending: Bool

    package init(
        updatedAt: Date,
        contentUpdatedAt: Date?,
        fetchedAt: [FieldTier: Date],
        nodeID: String? = nil,
        isChecksPending: Bool = false
    ) {
        self.updatedAt = updatedAt
        self.contentUpdatedAt = contentUpdatedAt
        self.fetchedAt = fetchedAt
        self.nodeID = nodeID
        self.isChecksPending = isChecksPending
    }

    /// Content was never fetched, or `updatedAt` advanced since it was.
    package var needsContent: Bool {
        guard let contentUpdatedAt else { return true }
        return updatedAt > contentUpdatedAt
    }
}

/// Normalized issue/PR cache (docs/github-fetch-redesign.md §8): one `nodes` row per issue/PR, slice membership in
/// `node_memberships`, and the epic parent chain in `node_ancestors`. Written by discovery and hydration; read through
/// `GitHubCacheStore.loadWorkspaceSnapshot`, which deduplicates nodes with notification and Copilot observations.
package protocol NodeCacheStore: Sendable {
    /// Upserts identity fields for every member, then replaces the slice's membership atomically (or only adds members
    /// when `syncMeta.isTruncated`, so a partial page never prunes cached items), deletes nodes left in no slice, and
    /// records the slice's sync state.
    func applyDiscovery(
        accountLogin: String,
        scope: WorkspaceScope,
        sourceKind: SourceKind,
        members: [NodeMembership],
        syncMeta: SourceSyncMetadata
    ) async throws

    /// Writes identity plus the given tiers' fields from hydrated items, leaving other tiers' cached fields and
    /// fetched-at times untouched. Writing `.slowMetadata` also replaces the item's stored parent chain.
    func upsertNodes(
        accountLogin: String,
        items: [TaskItem],
        nodeIDs: [TaskCanonicalID: String],
        tiers: Set<FieldTier>,
        at: Date
    ) async throws

    func nodeFetchStates(canonicalIDs: [TaskCanonicalID]) async throws -> [TaskCanonicalID: NodeFetchState]
}
