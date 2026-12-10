package import Domain
package import Foundation
package import GitHubAPI
package import Storage

/// How long hydrated tiers stay fresh before a sync refetches them (docs/github-fetch-redesign.md §7). Content needs
/// no TTL: it is refetched whenever discovery sees `updatedAt` advance.
package struct HydrationPolicy: Equatable, Sendable {
    /// CI, mergeability, review decision, and threads for the viewer's own PRs (authored, assigned, Personal repos).
    package var ownWorkVolatileTTL: TimeInterval
    /// Volatile fields for review requests, mentions, and issues.
    package var otherVolatileTTL: TimeInterval
    package var slowMetadataTTL: TimeInterval

    package init(
        ownWorkVolatileTTL: TimeInterval = 120,
        otherVolatileTTL: TimeInterval = 600,
        slowMetadataTTL: TimeInterval = 1_800
    ) {
        self.ownWorkVolatileTTL = ownWorkVolatileTTL
        self.otherVolatileTTL = otherVolatileTTL
        self.slowMetadataTTL = slowMetadataTTL
    }

    package static let `default` = HydrationPolicy()
}

/// A discovered node with every slice that found it in this sync.
package struct PlannedWorkNode: Equatable, Sendable {
    package let node: DiscoveredWorkNode
    package let slices: Set<WorkSearchSlice>

    package init(node: DiscoveredWorkNode, slices: Set<WorkSearchSlice>) {
        self.node = node
        self.slices = slices
    }
}

/// Decides which tiers each discovered node needs, ordered so the likely top tasks hydrate first.
package enum HydrationPlanner {
    package static func requests(
        for nodes: [PlannedWorkNode],
        states: [TaskCanonicalID: NodeFetchState],
        now: Date,
        policy: HydrationPolicy = .default,
        forceRefresh: Bool = false
    ) -> [WorkHydrationRequest] {
        let ordered = nodes.sorted { lhs, rhs in
            let lp = priority(of: lhs)
            let rp = priority(of: rhs)
            if lp != rp { return lp < rp }
            if lhs.node.updatedAt != rhs.node.updatedAt { return lhs.node.updatedAt > rhs.node.updatedAt }
            return lhs.node.canonicalID < rhs.node.canonicalID
        }
        return ordered.compactMap { planned in
            let tiers = tiers(
                for: planned, state: states[planned.node.canonicalID], now: now, policy: policy,
                forceRefresh: forceRefresh)
            guard !tiers.isEmpty else { return nil }
            return WorkHydrationRequest(
                canonicalID: planned.node.canonicalID,
                nodeID: planned.node.nodeID,
                kind: planned.node.kind,
                slices: planned.slices,
                tiers: tiers
            )
        }
    }

    static func tiers(
        for planned: PlannedWorkNode,
        state: NodeFetchState?,
        now: Date,
        policy: HydrationPolicy,
        forceRefresh: Bool
    ) -> Set<FieldTier> {
        guard let state else { return [.content, .volatile, .slowMetadata] }
        var tiers: Set<FieldTier> = []
        if state.needsContent {
            // A content change (new commit, comment, label) usually moves CI and review state too.
            tiers.formUnion([.content, .volatile])
        }
        let volatileTTL =
            planned.slices.isDisjoint(with: [.authoredPR, .assignedPR, .ownedRepo])
            ? policy.otherVolatileTTL : policy.ownWorkVolatileTTL
        if forceRefresh || isExpired(state.fetchedAt[.volatile], ttl: volatileTTL, now: now) {
            tiers.insert(.volatile)
        }
        if forceRefresh || isExpired(state.fetchedAt[.slowMetadata], ttl: policy.slowMetadataTTL, now: now) {
            tiers.insert(.slowMetadata)
        }
        return tiers
    }

    private static func isExpired(_ fetchedAt: Date?, ttl: TimeInterval, now: Date) -> Bool {
        guard let fetchedAt else { return true }
        return now.timeIntervalSince(fetchedAt) >= ttl
    }

    /// Membership-only estimate of rank: direct review requests and the viewer's PRs carry the strongest signals.
    private static func priority(of planned: PlannedWorkNode) -> Int {
        let sources = planned.node.sources
        if sources.contains(.reviewRequestedDirectly) { return 0 }
        if !planned.slices.isDisjoint(with: [.authoredPR, .assignedPR]) { return 1 }
        if planned.slices.contains(.assignedIssue) { return 2 }
        if planned.slices.contains(.reviewRequested) { return 3 }
        if planned.slices.contains(.mention) { return 4 }
        return 5
    }
}
