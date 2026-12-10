package import Domain

// Issue and PR work-node field model for GraphQL fetches (docs/github-fetch-redesign.md §4).
//
// Every field Right Meow reads from issue/PR nodes belongs to exactly one `FieldTier`, which says *when* it must be
// refetched. A `WorkFieldProfile` is the set of fields one request needs per node kind; `GitHubGraphQLQueries`
// generates documents from profiles so each search or batch only selects what its consumers read.

/// GraphQL object types a work field applies to.
package enum WorkNodeKind: String, CaseIterable, Sendable {
    case pullRequest = "PullRequest"
    case issue = "Issue"
}

/// One unit of selection on an issue/PR node. Declaration order is the order fields appear in generated documents.
package enum WorkField: String, CaseIterable, Sendable {
    // Identity
    case typeName
    case nodeID
    case number
    case state
    case isDraft
    case updatedAt
    case repository
    // Content
    case title
    case url
    case author
    case labels
    case latestActivity
    case reviewRequests
    case diffStats
    case issueType
    // Volatile
    case reviewDecision
    case checks
    case checkSuites
    case mergeable
    case mergeStateStatus
    case reviewThreads
    case blockers
    // Slow metadata
    case viewerPermission
    case projectStatus
    case parentChain

    package var tier: FieldTier {
        switch self {
        case .typeName, .nodeID, .number, .state, .isDraft, .updatedAt, .repository:
            .identity
        case .title, .url, .author, .labels, .latestActivity, .reviewRequests, .diffStats, .issueType:
            .content
        // `reviewDecision` decides ready-to-merge candidacy with the CI and mergeability fields, and approvals
        // aren't confirmed to advance `updatedAt`, so it refreshes with them.
        case .reviewDecision, .checks, .checkSuites, .mergeable, .mergeStateStatus, .reviewThreads, .blockers:
            .volatile
        case .viewerPermission, .projectStatus, .parentChain:
            .slowMetadata
        }
    }

    package var kinds: Set<WorkNodeKind> {
        switch self {
        case .typeName, .nodeID, .number, .state, .updatedAt, .repository, .title, .url, .author, .labels,
            .latestActivity, .projectStatus:
            [.pullRequest, .issue]
        case .isDraft, .reviewDecision, .reviewRequests, .diffStats, .checks, .checkSuites, .mergeable,
            .mergeStateStatus, .reviewThreads, .viewerPermission:
            [.pullRequest]
        case .issueType, .blockers, .parentChain:
            [.issue]
        }
    }

    /// Seed per-node cost in a `nodes(ids:)` batch, from Phase 0 measurements in a large org (github-api.md §5.4).
    /// The hydrator replaces these with observed costs per profile.
    var estimatedCostMs: Double {
        switch self {
        case .typeName, .nodeID, .number, .state, .isDraft, .updatedAt, .repository: 2
        case .title, .url, .issueType, .blockers, .viewerPermission: 4
        case .author, .labels, .projectStatus: 8
        case .diffStats, .parentChain: 15
        case .mergeable, .reviewThreads, .reviewRequests, .checkSuites: 25
        case .checks: 40
        case .latestActivity: 70
        case .reviewDecision: 100
        case .mergeStateStatus: 450
        }
    }

    /// `projectItems` is non-null: querying it without `read:project` makes GitHub null the whole node.
    package var requiresProjectScope: Bool {
        self == .projectStatus
    }

    /// GraphQL selection for this field on `kind`. Overlapping parents (`repository`, `commits(last: 1)`) are merged
    /// by GraphQL field merging, so fields can be combined freely.
    func selection(for kind: WorkNodeKind) -> String {
        switch self {
        case .typeName: "__typename"
        case .nodeID: "id"
        case .number: "number"
        case .state: "state"
        case .isDraft: "isDraft"
        case .updatedAt: "updatedAt"
        case .repository: "repository { name isArchived owner { login } }"
        case .title: "title"
        case .url: "url"
        // Avatars stay here until focused-card enrichment owns them (fetch redesign Phase 5).
        case .author: "author { login __typename avatarUrl(size: 64) }"
        case .labels: "labels(first: 20) { nodes { name } }"
        case .latestActivity:
            switch kind {
            case .pullRequest:
                """
                comments(last: 1) { nodes { author { login __typename } updatedAt } }
                reviews(last: 1) { nodes { author { login __typename } submittedAt updatedAt } }
                commits(last: 1) { nodes { commit { committedDate author { user { login } } } } }
                """
            case .issue:
                "comments(last: 1) { nodes { author { login __typename } updatedAt } }"
            }
        case .reviewDecision: "reviewDecision"
        case .reviewRequests:
            """
            reviewRequests(first: 20) {
              nodes { requestedReviewer { __typename ... on User { login } ... on Team { slug } } }
            }
            """
        case .diffStats: "additions deletions"
        case .issueType: "issueType { name }"
        // Aggregate counts give the failing count without fetching up to 50 context nodes per PR.
        case .checks:
            """
            commits(last: 1) { nodes { commit { statusCheckRollup { state contexts(first: 1) {
              checkRunCountsByState { state count } statusContextCountsByState { state count }
            } } } } }
            """
        case .checkSuites:
            """
            commits(last: 1) { nodes { commit {
              checkSuites(first: 20) { nodes { conclusion workflowRun { databaseId } } }
            } } }
            """
        case .mergeable: "mergeable"
        case .mergeStateStatus: "mergeStateStatus"
        case .reviewThreads: "reviewThreads(first: 20) { nodes { isResolved } }"
        case .blockers: "issueDependenciesSummary { blockedBy }"
        case .viewerPermission: "repository { viewerPermission }"
        case .projectStatus:
            """
            projectItems(first: 10, includeArchived: false) {
              nodes { status: fieldValueByName(name: "Status") { ... on ProjectV2ItemFieldSingleSelectValue { name } } }
            }
            """
        // GitHub sub-issues support up to 8 levels total (at most 7 ancestors above any issue).
        case .parentChain: Self.parentChain(depth: 7)
        }
    }

    private static func parentChain(depth: Int) -> String {
        guard depth > 0 else { return "" }
        let inner = parentChain(depth: depth - 1)
        return "parent { number repository { name owner { login } }\(inner.isEmpty ? "" : " \(inner)") }"
    }
}

/// The fields one request needs, per node kind.
package struct WorkFieldProfile: Hashable, Sendable {
    package let pullRequest: Set<WorkField>
    package let issue: Set<WorkField>

    /// Drops fields that don't apply to a kind, so callers can pass shared field sets.
    package init(pullRequest: Set<WorkField> = [], issue: Set<WorkField> = []) {
        self.pullRequest = pullRequest.filter { $0.kinds.contains(.pullRequest) }
        self.issue = issue.filter { $0.kinds.contains(.issue) }
    }

    package func fields(for kind: WorkNodeKind) -> Set<WorkField> {
        switch kind {
        case .pullRequest: pullRequest
        case .issue: issue
        }
    }

    private static let identity = Set(WorkField.allCases.filter { $0.tier == .identity })

    /// Read for every PR regardless of why it was found: card content, activity, and workflow approval
    /// (`checkSuites` + `viewerPermission`), which applies to any PR the viewer can approve.
    private static let pullRequestBase: Set<WorkField> =
        identity.union([.title, .url, .author, .labels, .latestActivity, .diffStats, .checkSuites, .viewerPermission])

    /// The viewer's own PRs (and Personal-namespace PRs) drive merge-conflict, CI, review, thread,
    /// ready-to-merge, and draft-ready signals.
    private static let pullRequestOwnerHealth: Set<WorkField> = [.reviewDecision, .checks, .mergeable, .reviewThreads]

    /// Every issue can be blocked (`mod.blocked`) or sit under an assigned epic (`mod.epic_sub_issue`).
    private static let issueBase: Set<WorkField> =
        identity.union([.title, .url, .author, .labels, .latestActivity, .blockers, .parentChain])

    /// Every field a slice's signals read (docs/github-fetch-redesign.md §4.1); hydration fetches the union across a
    /// node's slices, restricted to the requested tiers. `mergeStateStatus` is left to the ready-to-merge follow-up.
    package static func slice(_ slice: WorkSearchSlice, includeProjectStatus: Bool) -> Self {
        let projects: Set<WorkField> = includeProjectStatus ? [.projectStatus] : []
        switch slice {
        case .authoredPR, .assignedPR:
            return Self(pullRequest: pullRequestBase.union(pullRequestOwnerHealth).union(projects))
        case .reviewRequested:
            return Self(pullRequest: pullRequestBase.union([.reviewRequests, .checks]).union(projects))
        case .assignedIssue:
            return Self(issue: issueBase.union([.issueType]).union(projects))
        case .mention:
            return Self(pullRequest: pullRequestBase.union(projects), issue: issueBase.union(projects))
        case .ownedRepo:
            return Self(
                pullRequest: pullRequestBase.union(pullRequestOwnerHealth).union(projects),
                issue: issueBase.union(projects)
            )
        }
    }

    /// Discovery search for one slice: identity only. (Selecting `reviewRequests` in the search doubled the review
    /// search's latency on large orgs; `reviewRequestSources` resolves direct vs. team requests per changed PR.)
    package static func discovery(_ slice: WorkSearchSlice) -> Self {
        switch slice {
        case .authoredPR, .assignedPR, .reviewRequested:
            return Self(pullRequest: identity)
        case .assignedIssue:
            return Self(issue: identity)
        case .mention, .ownedRepo:
            return Self(pullRequest: identity, issue: identity)
        }
    }

    /// Hydration of one node: identity plus, for each requested tier, the union of what its slices' searches read.
    /// `reviewRequests` is left to discovery (it only decides membership sources) and `mergeStateStatus` to the
    /// ready-to-merge follow-up.
    package static func hydration(
        kind: WorkNodeKind,
        slices: Set<WorkSearchSlice>,
        tiers: Set<FieldTier>,
        includeProjectStatus: Bool
    ) -> Self {
        var fields = identity
        for slice in slices {
            let searched = Self.slice(slice, includeProjectStatus: includeProjectStatus).fields(for: kind)
            fields.formUnion(searched.filter { tiers.contains($0.tier) && $0 != .reviewRequests })
        }
        switch kind {
        case .pullRequest: return Self(pullRequest: fields)
        case .issue: return Self(issue: fields)
        }
    }

    /// Targeted single-PR refetch after an Event Streams event: every PR field, including `mergeStateStatus`.
    package static func singlePullRequest(includeProjectStatus: Bool) -> Self {
        Self(pullRequest: Set(WorkField.allCases.filter { includeProjectStatus || !$0.requiresProjectScope }))
    }

    /// Who a review request went to (the viewer directly, or which teams), for review-requested PRs that are new to the
    /// slice or changed since their sources were last resolved.
    package static let reviewRequestSources = Self(pullRequest: [.typeName, .nodeID, .reviewRequests])

    /// Follow-up lookup of `mergeStateStatus` for ready-to-merge candidates.
    package static let mergeStates = Self(pullRequest: [.typeName, .nodeID, .mergeStateStatus])
}
