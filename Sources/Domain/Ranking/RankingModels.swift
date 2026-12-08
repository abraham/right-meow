package import Foundation

package enum SignalCategory: String, Codable, Equatable, Sendable {
    case copilot
    case prBlocker
    case review
    case mention
    case prShip
    case assigned
    case repository
    case notification
    case modifier
    case time
}

package struct ScoreComponent: Equatable, Sendable {
    package let signalID: String
    package let delta: Double
    package let explanation: String
    package let category: SignalCategory

    package init(signalID: String, delta: Double, explanation: String, category: SignalCategory) {
        self.signalID = signalID
        self.delta = delta
        self.explanation = explanation
        self.category = category
    }
}

package enum ReasonSeverity: String, Codable, Equatable, Sendable {
    case critical
    case high
    case normal
    case info
}

package struct RankingReason: Equatable, Sendable {
    package let badgeText: String
    package let severity: ReasonSeverity
    package let signalID: String

    package init(badgeText: String, severity: ReasonSeverity, signalID: String) {
        self.badgeText = badgeText
        self.severity = severity
        self.signalID = signalID
    }
}

package struct RankedTask: Identifiable, Equatable, Sendable {
    package var id: TaskCanonicalID { item.canonicalID }
    package let item: TaskItem
    package let primarySignalID: String?
    package let deterministicScore: Double
    package let finalScore: Double
    package let components: [ScoreComponent]
    package let reasons: [RankingReason]
    package let aiAnnotation: AIAnnotation?

    package init(
        item: TaskItem,
        primarySignalID: String? = nil,
        deterministicScore: Double,
        finalScore: Double? = nil,
        components: [ScoreComponent] = [],
        reasons: [RankingReason] = [],
        aiAnnotation: AIAnnotation? = nil
    ) {
        self.item = item
        self.primarySignalID = primarySignalID
        self.deterministicScore = deterministicScore
        self.finalScore = finalScore ?? deterministicScore
        self.components = components
        self.reasons = reasons
        self.aiAnnotation = aiAnnotation
    }
}

package enum RankingPreset: String, Codable, Equatable, CaseIterable, Sendable {
    case balanced
    case unblockTeam
    case shipMyPRs
    case inboxTriage
}

package enum RankingSignalGroup: String, CaseIterable, Equatable, Sendable {
    case copilot = "Copilot"
    case pullRequests = "Pull Requests"
    case reviewsAndMentions = "Reviews & Mentions"
    case issuesAndRepos = "Issues & Repositories"
    case notifications = "Notifications"
    case boosts = "Boosts"
    case dampeners = "Dampeners"
    case time = "Time Dynamics"
}

package struct RankingSignalDefinition: Identifiable, Equatable, Sendable {
    package let id: String
    package let title: String
    package let detail: String
    package let baseWeightLabel: String
    package let group: RankingSignalGroup

    package init(
        id: String,
        title: String,
        detail: String,
        baseWeightLabel: String,
        group: RankingSignalGroup
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.baseWeightLabel = baseWeightLabel
        self.group = group
    }
}

package struct RankingPolicy: Codable, Equatable, Sendable {
    package static let minSignalMultiplier: Double = 0.1
    package static let maxSignalMultiplier: Double = 2.0
    package static let defaultSignalMultiplier: Double = 1.0
    package static let signalMultiplierStep: Double = 0.1

    package var preset: RankingPreset
    package var prioritizePRBlockers: Bool
    package var prioritizeCopilotSessions: Bool
    package var boostMentionsAndReviews: Bool
    package var includeDraftPRs: Bool
    /// Per-signal multipliers in `0.1...2.0`; omitted entries default to `1.0`.
    package var signalMultipliers: [String: Double]

    package static let balanced = Self(
        preset: .balanced,
        prioritizePRBlockers: true,
        prioritizeCopilotSessions: true,
        boostMentionsAndReviews: true,
        includeDraftPRs: true,
        signalMultipliers: [:]
    )

    package init(
        preset: RankingPreset = .balanced,
        prioritizePRBlockers: Bool = true,
        prioritizeCopilotSessions: Bool = true,
        boostMentionsAndReviews: Bool = true,
        includeDraftPRs: Bool = true,
        signalMultipliers: [String: Double] = [:]
    ) {
        self.preset = preset
        self.prioritizePRBlockers = prioritizePRBlockers
        self.prioritizeCopilotSessions = prioritizeCopilotSessions
        self.boostMentionsAndReviews = boostMentionsAndReviews
        self.includeDraftPRs = includeDraftPRs
        var normalized: [String: Double] = [:]
        for (signalID, value) in signalMultipliers {
            let clamped = Self.clampedSignalMultiplier(value)
            if abs(clamped - Self.defaultSignalMultiplier) >= 0.001 {
                normalized[signalID] = clamped
            }
        }
        self.signalMultipliers = normalized
    }

    private enum CodingKeys: String, CodingKey {
        case preset
        case prioritizePRBlockers
        case prioritizeCopilotSessions
        case boostMentionsAndReviews
        case includeDraftPRs
        case signalMultipliers
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let preset = try container.decode(RankingPreset.self, forKey: .preset)
        let prioritizePRBlockers = try container.decode(Bool.self, forKey: .prioritizePRBlockers)
        let prioritizeCopilotSessions = try container.decode(Bool.self, forKey: .prioritizeCopilotSessions)
        let boostMentionsAndReviews = try container.decode(Bool.self, forKey: .boostMentionsAndReviews)
        let includeDraftPRs = try container.decode(Bool.self, forKey: .includeDraftPRs)
        let rawMultipliers = try container.decodeIfPresent([String: Double].self, forKey: .signalMultipliers) ?? [:]
        self.init(
            preset: preset,
            prioritizePRBlockers: prioritizePRBlockers,
            prioritizeCopilotSessions: prioritizeCopilotSessions,
            boostMentionsAndReviews: boostMentionsAndReviews,
            includeDraftPRs: includeDraftPRs,
            signalMultipliers: rawMultipliers
        )
    }

    package static func clampedSignalMultiplier(_ value: Double) -> Double {
        guard value.isFinite else { return defaultSignalMultiplier }
        let clamped = min(max(value, minSignalMultiplier), maxSignalMultiplier)
        return (clamped * 10).rounded() / 10
    }

    package func multiplier(for signalID: String) -> Double {
        guard let raw = signalMultipliers[signalID] else {
            return Self.defaultSignalMultiplier
        }
        return Self.clampedSignalMultiplier(raw)
    }

    package mutating func setMultiplier(_ value: Double, for signalID: String) {
        let normalized = Self.clampedSignalMultiplier(value)
        if abs(normalized - Self.defaultSignalMultiplier) < 0.001 {
            signalMultipliers.removeValue(forKey: signalID)
        } else {
            signalMultipliers[signalID] = normalized
        }
    }

    package var hasCustomSignalMultipliers: Bool {
        !signalMultipliers.isEmpty
    }

    /// Canonical catalog of every deterministic ranking signal used by `RuleBasedPrioritizer`.
    package static let allSignals: [RankingSignalDefinition] = [
        // Copilot
        RankingSignalDefinition(
            id: "copilot.waiting_for_user",
            title: "Copilot waiting for you",
            detail: "Copilot cloud agent session paused for your input",
            baseWeightLabel: "+95",
            group: .copilot
        ),
        RankingSignalDefinition(
            id: "copilot.completed_review",
            title: "Copilot ready for review",
            detail: "Copilot cloud agent finished and is ready to review",
            baseWeightLabel: "+70",
            group: .copilot
        ),
        RankingSignalDefinition(
            id: "copilot.failed",
            title: "Copilot task failed",
            detail: "Copilot cloud agent session failed or timed out",
            baseWeightLabel: "+68",
            group: .copilot
        ),

        // Pull Requests
        RankingSignalDefinition(
            id: "pr.authored.merge_conflict",
            title: "PR merge conflict",
            detail: "Your open PR has merge conflicts",
            baseWeightLabel: "+90",
            group: .pullRequests
        ),
        RankingSignalDefinition(
            id: "pr.workflows_awaiting_approval",
            title: "Workflows awaiting approval",
            detail: "PR commits waiting for maintainer approval to run CI",
            baseWeightLabel: "+88",
            group: .pullRequests
        ),
        RankingSignalDefinition(
            id: "pr.authored.ci_failing",
            title: "PR failing CI checks",
            detail: "Your open PR has one or more failing checks",
            baseWeightLabel: "+85",
            group: .pullRequests
        ),
        RankingSignalDefinition(
            id: "pr.authored.changes_requested",
            title: "PR changes requested",
            detail: "A reviewer requested changes on your open PR",
            baseWeightLabel: "+80",
            group: .pullRequests
        ),
        RankingSignalDefinition(
            id: "pr.authored.unresolved_threads",
            title: "PR unresolved review comments",
            detail: "Your open PR has unresolved review threads to address",
            baseWeightLabel: "+72",
            group: .pullRequests
        ),
        RankingSignalDefinition(
            id: "pr.authored.ready_to_merge",
            title: "PR ready to merge",
            detail: "Approved, clean, and passing non-draft PR",
            baseWeightLabel: "+62",
            group: .pullRequests
        ),
        RankingSignalDefinition(
            id: "pr.draft.ready_for_review",
            title: "Draft PR with passing CI",
            detail: "Draft PR whose checks pass so it can be marked ready",
            baseWeightLabel: "+58",
            group: .pullRequests
        ),
        RankingSignalDefinition(
            id: "pr.assigned.open",
            title: "Assigned PR",
            detail: "Open PR assigned to you with no active blockers",
            baseWeightLabel: "+42",
            group: .pullRequests
        ),

        // Reviews & Mentions
        RankingSignalDefinition(
            id: "pr.review_requested.direct",
            title: "Direct review requested",
            detail: "You were directly requested to review an open PR",
            baseWeightLabel: "+75",
            group: .reviewsAndMentions
        ),
        RankingSignalDefinition(
            id: "mention.direct",
            title: "Direct @mention",
            detail: "Someone mentioned you and is waiting on your reply",
            baseWeightLabel: "+65",
            group: .reviewsAndMentions
        ),
        RankingSignalDefinition(
            id: "pr.review_requested.team",
            title: "Team review requested",
            detail: "Review requested via a team you belong to",
            baseWeightLabel: "+45",
            group: .reviewsAndMentions
        ),

        // Issues & Repositories
        RankingSignalDefinition(
            id: "issue.assigned",
            title: "Assigned issue",
            detail: "Open issue assigned to you",
            baseWeightLabel: "+50",
            group: .issuesAndRepos
        ),
        RankingSignalDefinition(
            id: "repo.open_pr",
            title: "Open PR in owned repo",
            detail: "Open PR in one of your Personal repositories",
            baseWeightLabel: "+40",
            group: .issuesAndRepos
        ),
        RankingSignalDefinition(
            id: "repo.open_issue",
            title: "Open issue in owned repo",
            detail: "Unassigned open issue in one of your Personal repositories",
            baseWeightLabel: "+30",
            group: .issuesAndRepos
        ),

        // Notifications
        RankingSignalDefinition(
            id: "notif.unread.author_or_comment",
            title: "Unread activity notification",
            detail: "Unread comment, author, assign, mention, review, or CI update",
            baseWeightLabel: "+35",
            group: .notifications
        ),
        RankingSignalDefinition(
            id: "notif.unread.subscribed",
            title: "Subscribed notification",
            detail: "Unread passive thread or state-change update",
            baseWeightLabel: "+15",
            group: .notifications
        ),

        // Boosts
        RankingSignalDefinition(
            id: "mod.security_or_bounty",
            title: "Security or bounty",
            detail: "Task has a security or bounty label or project column",
            baseWeightLabel: "+25",
            group: .boosts
        ),
        RankingSignalDefinition(
            id: "mod.snooze_woke",
            title: "Snooze expired",
            detail: "Task recently woke from a local snooze",
            baseWeightLabel: "+15",
            group: .boosts
        ),
        RankingSignalDefinition(
            id: "mod.epic_sub_issue",
            title: "Epic sub-issue",
            detail: "Sub-issue under an open epic assigned to you",
            baseWeightLabel: "+10",
            group: .boosts
        ),
        RankingSignalDefinition(
            id: "mod.small_pr_quick_win",
            title: "Small PR quick win",
            detail: "Review request with 150 or fewer changed lines",
            baseWeightLabel: "+8",
            group: .boosts
        ),
        RankingSignalDefinition(
            id: "mod.multi_source",
            title: "Multiple sources",
            detail: "Task appears across two or more independent channels",
            baseWeightLabel: "+6…+12",
            group: .boosts
        ),

        // Dampeners
        RankingSignalDefinition(
            id: "mod.review_ci_failing",
            title: "Review PR has failing CI",
            detail: "Someone else's review request whose checks are failing",
            baseWeightLabel: "-15",
            group: .dampeners
        ),
        RankingSignalDefinition(
            id: "mod.bot_author",
            title: "Bot-authored task",
            detail: "Automated bot PR or issue (excluding Copilot tasks)",
            baseWeightLabel: "-20",
            group: .dampeners
        ),
        RankingSignalDefinition(
            id: "mod.self_last_actor",
            title: "Waiting on reply",
            detail: "You were the last person to act with no active blocker",
            baseWeightLabel: "-25",
            group: .dampeners
        ),
        RankingSignalDefinition(
            id: "mod.parked",
            title: "Parked (Backlog / Icebox)",
            detail: "Task is in a Backlog, Icebox, Later, or On Hold column/label",
            baseWeightLabel: "-30",
            group: .dampeners
        ),
        RankingSignalDefinition(
            id: "mod.blocked",
            title: "Blocked task",
            detail: "Blocked by open issues or a Blocked column/label",
            baseWeightLabel: "-30",
            group: .dampeners
        ),
        RankingSignalDefinition(
            id: "mod.draft_pr",
            title: "Draft PR",
            detail: "WIP draft PR without passing CI or workflow approvals",
            baseWeightLabel: "-35",
            group: .dampeners
        ),

        // Time Dynamics
        RankingSignalDefinition(
            id: "time.adjustment",
            title: "Recency & aging",
            detail: "Freshness boost, overdue review aging, and stale backlog decay",
            baseWeightLabel: "-15…+18",
            group: .time
        ),
    ]
}

package struct RankingContext: Equatable, Sendable {
    package static let defaultSnoozeWakeWindow: TimeInterval = 7_200

    package let currentUserLogin: String
    package let scope: WorkspaceScope
    package let now: Date
    package let snoozedIDs: Set<TaskCanonicalID>
    package let skippedIDs: Set<TaskCanonicalID>
    /// Expiration timestamps for snoozes that recently woke within `defaultSnoozeWakeWindow`.
    package let recentlyExpiredSnoozeDates: [TaskCanonicalID: Date]

    package init(
        currentUserLogin: String,
        scope: WorkspaceScope,
        now: Date,
        snoozedIDs: Set<TaskCanonicalID> = [],
        skippedIDs: Set<TaskCanonicalID> = [],
        recentlyExpiredSnoozeDates: [TaskCanonicalID: Date] = [:]
    ) {
        self.currentUserLogin = currentUserLogin
        self.scope = scope
        self.now = now
        self.snoozedIDs = snoozedIDs
        self.skippedIDs = skippedIDs
        self.recentlyExpiredSnoozeDates = recentlyExpiredSnoozeDates
    }
}

package protocol TaskPrioritizing: Sendable {
    func rank(
        items: [TaskItem],
        context: RankingContext,
        policy: RankingPolicy
    ) -> [RankedTask]
}
