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
    package let deterministicScore: Double
    package let finalScore: Double
    package let components: [ScoreComponent]
    package let reasons: [RankingReason]
    package let aiAnnotation: AIAnnotation?

    package init(
        item: TaskItem,
        deterministicScore: Double,
        finalScore: Double? = nil,
        components: [ScoreComponent] = [],
        reasons: [RankingReason] = [],
        aiAnnotation: AIAnnotation? = nil
    ) {
        self.item = item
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

package struct RankingPolicy: Codable, Equatable, Sendable {
    package var preset: RankingPreset
    package var prioritizePRBlockers: Bool
    package var prioritizeCopilotSessions: Bool
    package var boostMentionsAndReviews: Bool
    package var includeDraftPRs: Bool

    package static let balanced = Self(
        preset: .balanced,
        prioritizePRBlockers: true,
        prioritizeCopilotSessions: true,
        boostMentionsAndReviews: true,
        includeDraftPRs: true
    )

    package init(
        preset: RankingPreset = .balanced,
        prioritizePRBlockers: Bool = true,
        prioritizeCopilotSessions: Bool = true,
        boostMentionsAndReviews: Bool = true,
        includeDraftPRs: Bool = true
    ) {
        self.preset = preset
        self.prioritizePRBlockers = prioritizePRBlockers
        self.prioritizeCopilotSessions = prioritizeCopilotSessions
        self.boostMentionsAndReviews = boostMentionsAndReviews
        self.includeDraftPRs = includeDraftPRs
    }
}

package struct RankingContext: Equatable, Sendable {
    package let currentUserLogin: String
    package let scope: WorkspaceScope
    package let now: Date
    package let snoozedIDs: Set<TaskCanonicalID>
    package let skippedIDs: Set<TaskCanonicalID>

    package init(
        currentUserLogin: String,
        scope: WorkspaceScope,
        now: Date,
        snoozedIDs: Set<TaskCanonicalID> = [],
        skippedIDs: Set<TaskCanonicalID> = []
    ) {
        self.currentUserLogin = currentUserLogin
        self.scope = scope
        self.now = now
        self.snoozedIDs = snoozedIDs
        self.skippedIDs = skippedIDs
    }
}

package protocol TaskPrioritizing: Sendable {
    func rank(
        items: [TaskItem],
        context: RankingContext,
        policy: RankingPolicy
    ) -> [RankedTask]
}
