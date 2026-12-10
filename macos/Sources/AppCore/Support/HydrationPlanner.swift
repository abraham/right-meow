package import Domain
package import Foundation
package import GitHubAPI
package import Storage

/// How long hydrated tiers stay fresh before they're refetched (docs/github-fetch-redesign.md §7). Content needs no
/// TTL: it's refetched whenever `updatedAt` advances. Volatile fields (CI, mergeability, review decision, threads,
/// blockers) change without bumping `updatedAt`, so they refresh on a TTL scaled by how much the node matters.
package struct HydrationPolicy: Equatable, Sendable {
    /// The focused #1 PR: refreshed on every sync.
    package var focusedVolatileTTL: TimeInterval
    /// The viewer's PRs whose cached checks are pending, to catch CI finishing.
    package var pendingChecksVolatileTTL: TimeInterval
    /// The viewer's other PRs (authored, assigned, Personal repos), and PRs with a live Event Stream.
    package var ownWorkVolatileTTL: TimeInterval
    /// Review-requested and mentioned PRs.
    package var otherPullRequestVolatileTTL: TimeInterval
    /// Issue blockers (`issueDependenciesSummary`): closing a blocker doesn't bump the blocked issue's `updatedAt`.
    package var issueVolatileTTL: TimeInterval
    package var slowMetadataTTL: TimeInterval
    /// Tiers expiring within this window count as due, so a sync landing just short of a TTL doesn't wait a whole
    /// extra interval.
    package var dueTolerance: TimeInterval

    package init(
        focusedVolatileTTL: TimeInterval = 60,
        pendingChecksVolatileTTL: TimeInterval = 120,
        ownWorkVolatileTTL: TimeInterval = 600,
        otherPullRequestVolatileTTL: TimeInterval = 900,
        issueVolatileTTL: TimeInterval = 600,
        slowMetadataTTL: TimeInterval = 1_800,
        dueTolerance: TimeInterval = 10
    ) {
        self.focusedVolatileTTL = focusedVolatileTTL
        self.pendingChecksVolatileTTL = pendingChecksVolatileTTL
        self.ownWorkVolatileTTL = ownWorkVolatileTTL
        self.otherPullRequestVolatileTTL = otherPullRequestVolatileTTL
        self.issueVolatileTTL = issueVolatileTTL
        self.slowMetadataTTL = slowMetadataTTL
        self.dueTolerance = dueTolerance
    }

    package static let `default` = HydrationPolicy()
}

/// What the queue looks like right now, which shortens or relaxes volatile TTLs.
package struct HydrationContext: Equatable, Sendable {
    package var focusedID: TaskCanonicalID?
    /// PRs with a connected Event Stream: their events invalidate volatile fields immediately.
    package var streamedIDs: Set<TaskCanonicalID>

    package init(focusedID: TaskCanonicalID? = nil, streamedIDs: Set<TaskCanonicalID> = []) {
        self.focusedID = focusedID
        self.streamedIDs = streamedIDs
    }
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
    private static let ownWorkSlices: Set<WorkSearchSlice> = [.authoredPR, .assignedPR, .ownedRepo]

    package static func requests(
        for nodes: [PlannedWorkNode],
        states: [TaskCanonicalID: NodeFetchState],
        now: Date,
        policy: HydrationPolicy = .default,
        context: HydrationContext = HydrationContext(),
        forceRefresh: Bool = false
    ) -> [WorkHydrationRequest] {
        let ordered = nodes.sorted { lhs, rhs in
            let lp = priority(of: lhs, context: context)
            let rp = priority(of: rhs, context: context)
            if lp != rp { return lp < rp }
            if lhs.node.updatedAt != rhs.node.updatedAt { return lhs.node.updatedAt > rhs.node.updatedAt }
            return lhs.node.canonicalID < rhs.node.canonicalID
        }
        return ordered.compactMap { planned in
            let tiers = tiers(
                for: planned, state: states[planned.node.canonicalID], now: now, policy: policy, context: context,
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

    /// When the earliest cached tier comes due (`now` for anything never fetched), or nil when there's nothing to
    /// refresh. The scheduler uses it to run a volatile-only refresh between full syncs.
    package static func nextDueDate(
        for nodes: [PlannedWorkNode],
        states: [TaskCanonicalID: NodeFetchState],
        now: Date,
        policy: HydrationPolicy = .default,
        context: HydrationContext = HydrationContext()
    ) -> Date? {
        var earliest: Date?
        for planned in nodes {
            guard let state = states[planned.node.canonicalID] else { return now }
            let volatileTTL = volatileTTL(for: planned, state: state, policy: policy, context: context)
            for (tier, ttl) in [(FieldTier.volatile, volatileTTL), (.slowMetadata, policy.slowMetadataTTL)] {
                guard let fetchedAt = state.fetchedAt[tier] else { return now }
                let due = fetchedAt.addingTimeInterval(max(ttl - policy.dueTolerance, 0))
                earliest = min(earliest ?? due, due)
            }
        }
        return earliest
    }

    static func tiers(
        for planned: PlannedWorkNode,
        state: NodeFetchState?,
        now: Date,
        policy: HydrationPolicy,
        context: HydrationContext = HydrationContext(),
        forceRefresh: Bool
    ) -> Set<FieldTier> {
        guard let state else { return [.content, .volatile, .slowMetadata] }
        var tiers: Set<FieldTier> = []
        if state.needsContent {
            // A content change (new commit, comment, label) usually moves CI and review state too.
            tiers.formUnion([.content, .volatile])
        }
        let volatileTTL = volatileTTL(for: planned, state: state, policy: policy, context: context)
        if forceRefresh || isDue(state.fetchedAt[.volatile], ttl: volatileTTL, now: now, policy: policy) {
            tiers.insert(.volatile)
        }
        if forceRefresh || isDue(state.fetchedAt[.slowMetadata], ttl: policy.slowMetadataTTL, now: now, policy: policy)
        {
            tiers.insert(.slowMetadata)
        }
        return tiers
    }

    /// §7: focused first, then live streams (events cover them), then issues, the viewer's PRs, and everything else.
    static func volatileTTL(
        for planned: PlannedWorkNode,
        state: NodeFetchState,
        policy: HydrationPolicy,
        context: HydrationContext
    ) -> TimeInterval {
        let id = planned.node.canonicalID
        if id == context.focusedID { return policy.focusedVolatileTTL }
        if context.streamedIDs.contains(id) { return policy.ownWorkVolatileTTL }
        if planned.node.kind != .pullRequest { return policy.issueVolatileTTL }
        guard !planned.slices.isDisjoint(with: ownWorkSlices) else { return policy.otherPullRequestVolatileTTL }
        return state.isChecksPending ? policy.pendingChecksVolatileTTL : policy.ownWorkVolatileTTL
    }

    private static func isDue(_ fetchedAt: Date?, ttl: TimeInterval, now: Date, policy: HydrationPolicy) -> Bool {
        guard let fetchedAt else { return true }
        return now.timeIntervalSince(fetchedAt) >= ttl - policy.dueTolerance
    }

    /// Membership-only estimate of rank: the focused card, then direct review requests and the viewer's PRs.
    private static func priority(of planned: PlannedWorkNode, context: HydrationContext) -> Int {
        let sources = planned.node.sources
        if planned.node.canonicalID == context.focusedID { return -1 }
        if sources.contains(.reviewRequestedDirectly) { return 0 }
        if !planned.slices.isDisjoint(with: [.authoredPR, .assignedPR]) { return 1 }
        if planned.slices.contains(.assignedIssue) { return 2 }
        if planned.slices.contains(.reviewRequested) { return 3 }
        if planned.slices.contains(.mention) { return 4 }
        return 5
    }
}
