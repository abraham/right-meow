package import Foundation

package enum RankingSignalID: String, CaseIterable, Codable, Equatable, Hashable, Comparable, Sendable {
    // Copilot
    case copilotWaitingForUser = "copilot.waiting_for_user"
    case copilotCompletedReview = "copilot.completed_review"
    case copilotFailed = "copilot.failed"

    // Pull Requests
    case prAuthoredMergeConflict = "pr.authored.merge_conflict"
    case prWorkflowsAwaitingApproval = "pr.workflows_awaiting_approval"
    case prAuthoredCIFailing = "pr.authored.ci_failing"
    case prAuthoredChangesRequested = "pr.authored.changes_requested"
    case prAuthoredUnresolvedThreads = "pr.authored.unresolved_threads"
    case prAuthoredReadyToMerge = "pr.authored.ready_to_merge"
    case prDraftReadyForReview = "pr.draft.ready_for_review"
    case prAssignedOpen = "pr.assigned.open"
    case prAuthoredOpen = "pr.authored.open"

    // Reviews & Mentions
    case prReviewRequestedDirect = "pr.review_requested.direct"
    case mentionDirect = "mention.direct"
    case prReviewRequestedTeam = "pr.review_requested.team"

    // Issues & Repositories
    case issueAssigned = "issue.assigned"
    case repoOpenPR = "repo.open_pr"
    case repoOpenIssue = "repo.open_issue"

    // Notifications
    case notifUnreadAuthorOrComment = "notif.unread.author_or_comment"
    case notifUnreadSubscribed = "notif.unread.subscribed"

    // Boosts
    case modSecurityOrBounty = "mod.security_or_bounty"
    case modSnoozeWoke = "mod.snooze_woke"
    case modEpicSubIssue = "mod.epic_sub_issue"
    case modSmallPRQuickWin = "mod.small_pr_quick_win"
    case modMultiSource = "mod.multi_source"

    // Dampeners
    case modReviewCIFailing = "mod.review_ci_failing"
    case modBotAuthor = "mod.bot_author"
    case modSelfLastActor = "mod.self_last_actor"
    case modParked = "mod.parked"
    case modBlocked = "mod.blocked"
    case modDraftPR = "mod.draft_pr"

    // Time Dynamics
    case timeAdjustment = "time.adjustment"

    // Non-configurable system / AI signals
    case secondaryCapAdjustment = "system.secondary_cap"
    case fallbackOpen = "fallback.open"
    case aiRefinementOnDevice = "ai.refinement.onDeviceSimple"
    case aiRefinementRemote = "ai.refinement.remoteComplex"

    package static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    package static func aiRefinement(for tier: AICapabilityTier) -> Self {
        switch tier {
        case .onDeviceSimple: .aiRefinementOnDevice
        case .remoteComplex: .aiRefinementRemote
        }
    }

    /// Canonical base weight or bounded range for every deterministic signal.
    package var baseWeight: Double {
        guard case .fixed(let value) = definition?.weight else { return 0 }
        return value
    }

    /// Canonical metadata, base weight, and policy wiring for user-configurable deterministic signals
    /// (`nil` for system/AI signals).
    package var definition: RankingSignalDefinition? {
        Self.definitions[self]
    }

    private static let definitions: [Self: RankingSignalDefinition] = Dictionary(
        uniqueKeysWithValues: allCases.compactMap { id in id.makeDefinition().map { (id, $0) } }
    )

    private func makeDefinition() -> RankingSignalDefinition? {
        switch self {
        case .copilotWaitingForUser:
            RankingSignalDefinition(
                id: self,
                title: "Copilot waiting for you",
                detail: "Copilot cloud agent session paused for your input",
                weight: .fixed(95),
                group: .copilot,
                category: .copilot,
                severity: .critical,
                presetBoosts: [.shipMyPRs: 10],
                toggle: .copilotSessions
            )
        case .copilotCompletedReview:
            RankingSignalDefinition(
                id: self,
                title: "Copilot ready for review",
                detail: "Copilot cloud agent finished and is ready to review",
                weight: .fixed(70),
                group: .copilot,
                category: .copilot,
                severity: .high,
                presetBoosts: [.shipMyPRs: 10],
                toggle: .copilotSessions
            )
        case .copilotFailed:
            RankingSignalDefinition(
                id: self,
                title: "Copilot task failed",
                detail: "Copilot cloud agent session failed or timed out",
                weight: .fixed(68),
                group: .copilot,
                category: .copilot,
                severity: .high,
                presetBoosts: [.shipMyPRs: 10],
                toggle: .copilotSessions
            )
        case .prAuthoredMergeConflict:
            RankingSignalDefinition(
                id: self,
                title: "PR merge conflict",
                detail: "Your open PR has merge conflicts",
                weight: .fixed(90),
                group: .pullRequests,
                category: .prBlocker,
                severity: .critical,
                presetBoosts: [.shipMyPRs: 15],
                toggle: .prBlockers
            )
        case .prWorkflowsAwaitingApproval:
            RankingSignalDefinition(
                id: self,
                title: "Workflows awaiting approval",
                detail: "PR commits waiting for maintainer approval to run CI",
                weight: .fixed(88),
                group: .pullRequests,
                category: .prBlocker,
                severity: .critical,
                presetBoosts: [.unblockTeam: 10, .shipMyPRs: 10],
                toggle: .prBlockers
            )
        case .prAuthoredCIFailing:
            RankingSignalDefinition(
                id: self,
                title: "PR failing CI checks",
                detail: "Your open PR has one or more failing checks",
                weight: .fixed(85),
                group: .pullRequests,
                category: .prBlocker,
                severity: .critical,
                presetBoosts: [.shipMyPRs: 15],
                toggle: .prBlockers
            )
        case .prAuthoredChangesRequested:
            RankingSignalDefinition(
                id: self,
                title: "PR changes requested",
                detail: "A reviewer requested changes on your open PR",
                weight: .fixed(80),
                group: .pullRequests,
                category: .prBlocker,
                severity: .high,
                presetBoosts: [.shipMyPRs: 15],
                toggle: .prBlockers
            )
        case .prAuthoredUnresolvedThreads:
            RankingSignalDefinition(
                id: self,
                title: "PR unresolved review comments",
                detail: "Your open PR has unresolved review threads to address",
                weight: .fixed(72),
                group: .pullRequests,
                category: .prBlocker,
                severity: .high,
                presetBoosts: [.shipMyPRs: 15],
                toggle: .prBlockers
            )
        case .prAuthoredReadyToMerge:
            RankingSignalDefinition(
                id: self,
                title: "PR ready to merge",
                detail: "Approved, clean, and passing non-draft PR",
                weight: .fixed(62),
                group: .pullRequests,
                category: .prShip,
                severity: .high,
                presetBoosts: [.shipMyPRs: 15]
            )
        case .prDraftReadyForReview:
            RankingSignalDefinition(
                id: self,
                title: "Draft PR with passing CI",
                detail: "Draft PR whose checks pass so it can be marked ready",
                weight: .fixed(58),
                group: .pullRequests,
                category: .prShip,
                severity: .high,
                presetBoosts: [.shipMyPRs: 15]
            )
        case .prAssignedOpen:
            RankingSignalDefinition(
                id: self,
                title: "Assigned PR",
                detail: "Open PR assigned to you with no active blockers",
                weight: .fixed(42),
                group: .pullRequests,
                category: .assigned,
                presetBoosts: [.inboxTriage: 10]
            )
        case .prAuthoredOpen:
            RankingSignalDefinition(
                id: self,
                title: "Authored open PR",
                detail: "Your open non-draft PR waiting on review with no active blockers",
                weight: .fixed(25),
                group: .pullRequests,
                category: .prShip,
                severity: .info,
                presetBoosts: [.shipMyPRs: 10]
            )
        case .prReviewRequestedDirect:
            RankingSignalDefinition(
                id: self,
                title: "Direct review requested",
                detail: "You were directly requested to review an open PR",
                weight: .fixed(75),
                group: .reviewsAndMentions,
                category: .review,
                severity: .high,
                presetBoosts: [.unblockTeam: 15],
                toggle: .mentionsAndReviews
            )
        case .mentionDirect:
            RankingSignalDefinition(
                id: self,
                title: "Direct @mention",
                detail: "Someone mentioned you and is waiting on your reply",
                weight: .fixed(65),
                group: .reviewsAndMentions,
                category: .mention,
                severity: .high,
                presetBoosts: [.unblockTeam: 10],
                toggle: .mentionsAndReviews
            )
        case .prReviewRequestedTeam:
            RankingSignalDefinition(
                id: self,
                title: "Team review requested",
                detail: "Review requested via a team you belong to",
                weight: .fixed(45),
                group: .reviewsAndMentions,
                category: .review,
                presetBoosts: [.unblockTeam: 15],
                toggle: .mentionsAndReviews
            )
        case .issueAssigned:
            RankingSignalDefinition(
                id: self,
                title: "Assigned issue",
                detail: "Open issue assigned to you",
                weight: .fixed(50),
                group: .issuesAndRepos,
                category: .assigned,
                presetBoosts: [.inboxTriage: 10]
            )
        case .repoOpenPR:
            RankingSignalDefinition(
                id: self,
                title: "Open PR in owned repo",
                detail: "Open PR in one of your Personal repositories",
                weight: .fixed(40),
                group: .issuesAndRepos,
                category: .repository
            )
        case .repoOpenIssue:
            RankingSignalDefinition(
                id: self,
                title: "Open issue in owned repo",
                detail: "Unassigned open issue in one of your Personal repositories",
                weight: .fixed(30),
                group: .issuesAndRepos,
                category: .repository
            )
        case .notifUnreadAuthorOrComment:
            RankingSignalDefinition(
                id: self,
                title: "Unread activity notification",
                detail: "Unread comment, author, assign, mention, review, or CI update",
                weight: .fixed(35),
                group: .notifications,
                category: .notification,
                presetBoosts: [.inboxTriage: 15]
            )
        case .notifUnreadSubscribed:
            RankingSignalDefinition(
                id: self,
                title: "Subscribed notification",
                detail: "Unread passive thread or state-change update",
                weight: .fixed(15),
                group: .notifications,
                category: .notification,
                severity: .info,
                presetBoosts: [.inboxTriage: 15]
            )
        case .modSecurityOrBounty:
            RankingSignalDefinition(
                id: self,
                title: "Security or bounty",
                detail: "Task has a security or bounty label or project column",
                weight: .fixed(25),
                group: .boosts,
                category: .modifier,
                severity: .high
            )
        case .modSnoozeWoke:
            RankingSignalDefinition(
                id: self,
                title: "Snooze expired",
                detail: "Task recently woke from a local snooze",
                weight: .fixed(15),
                group: .boosts,
                category: .modifier
            )
        case .modEpicSubIssue:
            RankingSignalDefinition(
                id: self,
                title: "Epic sub-issue",
                detail: "Sub-issue under an open epic assigned to you",
                weight: .fixed(10),
                group: .boosts,
                category: .modifier
            )
        case .modSmallPRQuickWin:
            RankingSignalDefinition(
                id: self,
                title: "Small PR quick win",
                detail: "Review request with 150 or fewer changed lines",
                weight: .fixed(8),
                group: .boosts,
                category: .modifier
            )
        case .modMultiSource:
            RankingSignalDefinition(
                id: self,
                title: "Multiple sources",
                detail: "Task appears across two or more independent channels",
                weight: .range(
                    min: RankingTuning.default.multiSourcePointsPerExtraChannel,
                    max: RankingTuning.default.multiSourceCap
                ),
                group: .boosts,
                category: .modifier
            )
        case .modReviewCIFailing:
            RankingSignalDefinition(
                id: self,
                title: "Review PR has failing CI",
                detail: "Someone else's review request whose checks are failing",
                weight: .fixed(-15),
                group: .dampeners,
                category: .modifier
            )
        case .modBotAuthor:
            RankingSignalDefinition(
                id: self,
                title: "Bot-authored task",
                detail: "Automated bot PR or issue (excluding Copilot tasks)",
                weight: .fixed(-20),
                group: .dampeners,
                category: .modifier
            )
        case .modSelfLastActor:
            RankingSignalDefinition(
                id: self,
                title: "Waiting on reply",
                detail: "You were the last person to act with no active blocker",
                weight: .fixed(-25),
                group: .dampeners,
                category: .modifier
            )
        case .modParked:
            RankingSignalDefinition(
                id: self,
                title: "Parked (Backlog / Icebox)",
                detail: "Task is in a Backlog, Icebox, Later, or On Hold column/label",
                weight: .fixed(-30),
                group: .dampeners,
                category: .modifier,
                severity: .info
            )
        case .modBlocked:
            RankingSignalDefinition(
                id: self,
                title: "Blocked task",
                detail: "Blocked by open issues or a Blocked column/label",
                weight: .fixed(-30),
                group: .dampeners,
                category: .modifier,
                severity: .info
            )
        case .modDraftPR:
            RankingSignalDefinition(
                id: self,
                title: "Draft PR",
                detail: "WIP draft PR without passing CI or workflow approvals",
                weight: .fixed(-35),
                group: .dampeners,
                category: .modifier
            )
        case .timeAdjustment:
            RankingSignalDefinition(
                id: self,
                title: "Recency & aging",
                detail: "Freshness boost, overdue review aging, and stale backlog decay",
                weight: .range(
                    min: RankingTuning.default.timeAdjustmentRange.lowerBound,
                    max: RankingTuning.default.timeAdjustmentRange.upperBound
                ),
                group: .time,
                category: .time
            )
        case .secondaryCapAdjustment, .fallbackOpen, .aiRefinementOnDevice, .aiRefinementRemote:
            nil
        }
    }
}

package enum RankingSignalWeight: Equatable, Sendable {
    case fixed(Double)
    case range(min: Double, max: Double)

    package var label: String {
        switch self {
        case .fixed(let value):
            Self.signedIntLabel(value)
        case .range(let minVal, let maxVal):
            "\(Self.signedIntLabel(minVal))…\(Self.signedIntLabel(maxVal))"
        }
    }

    private static func signedIntLabel(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return rounded >= 0 ? "+\(rounded)" : "\(rounded)"
    }
}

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
    package let signalID: RankingSignalID
    package let delta: Double
    package let explanation: String
    package let category: SignalCategory
    /// Reason badge this component can surface on the Focus Card; `nil` for score-only adjustments.
    package let badgeText: String?

    package init(
        signalID: RankingSignalID,
        delta: Double,
        explanation: String,
        category: SignalCategory,
        badgeText: String? = nil
    ) {
        self.signalID = signalID
        self.delta = delta
        self.explanation = explanation
        self.category = category
        self.badgeText = badgeText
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
    package let signalID: RankingSignalID

    package init(badgeText: String, severity: ReasonSeverity, signalID: RankingSignalID) {
        self.badgeText = badgeText
        self.severity = severity
        self.signalID = signalID
    }
}

package struct RankedTask: Identifiable, Equatable, Sendable {
    package var id: TaskCanonicalID { item.canonicalID }
    package let item: TaskItem
    package let primarySignalID: RankingSignalID?
    package let deterministicScore: Double
    package let finalScore: Double
    package let components: [ScoreComponent]
    package let reasons: [RankingReason]
    package let aiAnnotation: AIAnnotation?

    package var primarySignalScore: Double {
        guard let primarySignalID else { return 0 }
        return components.first { $0.signalID == primarySignalID }?.delta ?? 0
    }

    /// Most urgent tier across every matched signal and modifier, not just the reasons that fit on the card.
    package var urgency: FocusUrgencyTier {
        FocusUrgencyTier(signalIDs: [primarySignalID].compactMap { $0 } + components.map(\.signalID))
    }

    package init(
        item: TaskItem,
        primarySignalID: RankingSignalID? = nil,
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

/// Settings toggles that scale a family of signals down while turned off.
package enum RankingToggle: Equatable, Sendable {
    case prBlockers
    case copilotSessions
    case mentionsAndReviews

    package func isEnabled(in policy: RankingPolicy) -> Bool {
        switch self {
        case .prBlockers: policy.prioritizePRBlockers
        case .copilotSessions: policy.prioritizeCopilotSessions
        case .mentionsAndReviews: policy.boostMentionsAndReviews
        }
    }

    /// Weight scale applied to this toggle's signals while it's off.
    package var disabledScale: Double {
        switch self {
        case .prBlockers: 0.50
        case .copilotSessions: 0.45
        case .mentionsAndReviews: 0.70
        }
    }
}

package struct RankingSignalDefinition: Identifiable, Equatable, Sendable {
    package let id: RankingSignalID
    package let title: String
    package let detail: String
    package let weight: RankingSignalWeight
    package let group: RankingSignalGroup
    /// Category recorded on the signal's `ScoreComponent`.
    package let category: SignalCategory
    /// Severity of the signal's `RankingReason` badge, when it shows one.
    package let severity: ReasonSeverity
    /// Points added to the base weight under each preset; presets not listed add nothing.
    package let presetBoosts: [RankingPreset: Double]
    /// Settings toggle that scales this signal down while off.
    package let toggle: RankingToggle?

    package var baseWeightLabel: String { weight.label }

    package init(
        id: RankingSignalID,
        title: String,
        detail: String,
        weight: RankingSignalWeight,
        group: RankingSignalGroup,
        category: SignalCategory,
        severity: ReasonSeverity = .normal,
        presetBoosts: [RankingPreset: Double] = [:],
        toggle: RankingToggle? = nil
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.weight = weight
        self.group = group
        self.category = category
        self.severity = severity
        self.presetBoosts = presetBoosts
        self.toggle = toggle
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
    package var signalMultipliers: [RankingSignalID: Double]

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
        signalMultipliers: [RankingSignalID: Double] = [:]
    ) {
        self.preset = preset
        self.prioritizePRBlockers = prioritizePRBlockers
        self.prioritizeCopilotSessions = prioritizeCopilotSessions
        self.boostMentionsAndReviews = boostMentionsAndReviews
        self.includeDraftPRs = includeDraftPRs
        var normalized: [RankingSignalID: Double] = [:]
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
        // Decode as [String: Double] so persisted preferences stay wire-compatible and ignore retired/unknown keys.
        let rawMultipliers = try container.decodeIfPresent([String: Double].self, forKey: .signalMultipliers) ?? [:]
        var typedMultipliers: [RankingSignalID: Double] = [:]
        for (rawKey, value) in rawMultipliers {
            if let signalID = RankingSignalID(rawValue: rawKey) {
                typedMultipliers[signalID] = value
            }
        }
        self.init(
            preset: preset,
            prioritizePRBlockers: prioritizePRBlockers,
            prioritizeCopilotSessions: prioritizeCopilotSessions,
            boostMentionsAndReviews: boostMentionsAndReviews,
            includeDraftPRs: includeDraftPRs,
            signalMultipliers: typedMultipliers
        )
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(preset, forKey: .preset)
        try container.encode(prioritizePRBlockers, forKey: .prioritizePRBlockers)
        try container.encode(prioritizeCopilotSessions, forKey: .prioritizeCopilotSessions)
        try container.encode(boostMentionsAndReviews, forKey: .boostMentionsAndReviews)
        try container.encode(includeDraftPRs, forKey: .includeDraftPRs)
        let rawMultipliers = Dictionary(uniqueKeysWithValues: signalMultipliers.map { ($0.key.rawValue, $0.value) })
        try container.encode(rawMultipliers, forKey: .signalMultipliers)
    }

    package static func clampedSignalMultiplier(_ value: Double) -> Double {
        guard value.isFinite else { return defaultSignalMultiplier }
        let clamped = min(max(value, minSignalMultiplier), maxSignalMultiplier)
        return (clamped * 10).rounded() / 10
    }

    package func multiplier(for signalID: RankingSignalID) -> Double {
        guard let raw = signalMultipliers[signalID] else {
            return Self.defaultSignalMultiplier
        }
        return Self.clampedSignalMultiplier(raw)
    }

    package mutating func setMultiplier(_ value: Double, for signalID: RankingSignalID) {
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

    /// Canonical catalog of every user-configurable deterministic ranking signal, derived from `RankingSignalID`.
    package static let allSignals: [RankingSignalDefinition] = RankingSignalID.allCases.compactMap(\.definition)
}

package struct RankingContext: Equatable, Sendable {
    package let currentUserLogin: String
    package let scope: WorkspaceScope
    package let now: Date
    package let snoozedIDs: Set<TaskCanonicalID>
    package let skippedIDs: Set<TaskCanonicalID>
    /// Expiration timestamps for snoozes that recently woke within `RankingTuning.snoozeWakeWindow`.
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
