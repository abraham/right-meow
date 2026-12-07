package import Foundation

package struct TaskCanonicalID: Codable, Equatable, Hashable, Comparable, Sendable {
    package let rawValue: String

    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    package static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

package enum TaskKind: String, Codable, Equatable, Hashable, Sendable {
    case pullRequest
    case issue
    case copilotSession
    case notificationOnly
}

package enum NotificationReason: String, Codable, Equatable, Hashable, Sendable {
    case reviewRequested = "review_requested"
    case mention
    case assign
    case author
    case ciActivity = "ci_activity"
    case comment
    case stateChange = "state_change"
    case subscribed
    case other
}

package enum TaskSource: Codable, Equatable, Hashable, Sendable {
    case assignedIssue
    case authoredPR
    case assignedPR
    case reviewRequestedDirectly
    case reviewRequestedViaTeam(teamSlug: String)
    case directMention
    case unreadNotification(reason: NotificationReason)
    case copilotAgentTask(taskID: String)
}

package enum SignalAvailability<Value: Equatable & Sendable>: Equatable, Sendable {
    case known(Value)
    case unknown(reason: String)
}

package enum MergeableState: String, Codable, Equatable, Sendable {
    case clean
    case conflicting
    case behind
    case blocked
}

package enum ChecksRollup: Equatable, Sendable {
    case passing
    case failing(count: Int)
    case pending
}

package enum ReviewDecision: String, Codable, Equatable, Sendable {
    case approved
    case changesRequested
    case reviewRequired
}

package struct PRHealth: Equatable, Sendable {
    package let isDraft: Bool
    package let mergeableState: SignalAvailability<MergeableState>
    package let checksState: SignalAvailability<ChecksRollup>
    package let reviewDecision: SignalAvailability<ReviewDecision>
    package let hasUnresolvedReviewThreads: SignalAvailability<Bool>
    package let additions: Int?
    package let deletions: Int?

    package init(
        isDraft: Bool,
        mergeableState: SignalAvailability<MergeableState>,
        checksState: SignalAvailability<ChecksRollup>,
        reviewDecision: SignalAvailability<ReviewDecision>,
        hasUnresolvedReviewThreads: SignalAvailability<Bool>,
        additions: Int? = nil,
        deletions: Int? = nil
    ) {
        self.isDraft = isDraft
        self.mergeableState = mergeableState
        self.checksState = checksState
        self.reviewDecision = reviewDecision
        self.hasUnresolvedReviewThreads = hasUnresolvedReviewThreads
        self.additions = additions
        self.deletions = deletions
    }
}

package enum CopilotSessionState: String, Codable, Equatable, Sendable {
    case queued
    case inProgress = "in_progress"
    case waitingForUser = "waiting_for_user"
    case completed
    case failed
    case idle
    case timedOut = "timed_out"
    case cancelled
    case unknown
}

package struct TaskItem: Identifiable, Equatable, Sendable {
    package var id: TaskCanonicalID { canonicalID }
    package let canonicalID: TaskCanonicalID
    package let repoOwner: String
    package let repoName: String
    package let kind: TaskKind
    package let number: Int?
    package let title: String
    package let url: URL
    package let authorLogin: String
    package let isAuthorBot: Bool
    package let sources: Set<TaskSource>
    package let isOpen: Bool
    package let updatedAt: Date
    package let lastHumanActivityAt: Date?
    package let lastActivityByCurrentUser: Bool
    package let prHealth: PRHealth?
    package let copilotState: CopilotSessionState?
    package let linkedPRNumber: Int?
    package let linkedIssueNumber: Int?
    package let notificationThreadID: String?
    package let snoozeExpiredAt: Date?

    package init(
        canonicalID: TaskCanonicalID,
        repoOwner: String,
        repoName: String,
        kind: TaskKind,
        number: Int? = nil,
        title: String,
        url: URL,
        authorLogin: String,
        isAuthorBot: Bool = false,
        sources: Set<TaskSource>,
        isOpen: Bool = true,
        updatedAt: Date,
        lastHumanActivityAt: Date? = nil,
        lastActivityByCurrentUser: Bool = false,
        prHealth: PRHealth? = nil,
        copilotState: CopilotSessionState? = nil,
        linkedPRNumber: Int? = nil,
        linkedIssueNumber: Int? = nil,
        notificationThreadID: String? = nil,
        snoozeExpiredAt: Date? = nil
    ) {
        self.canonicalID = canonicalID
        self.repoOwner = repoOwner
        self.repoName = repoName
        self.kind = kind
        self.number = number
        self.title = title
        self.url = url
        self.authorLogin = authorLogin
        self.isAuthorBot = isAuthorBot
        self.sources = sources
        self.isOpen = isOpen
        self.updatedAt = updatedAt
        self.lastHumanActivityAt = lastHumanActivityAt
        self.lastActivityByCurrentUser = lastActivityByCurrentUser
        self.prHealth = prHealth
        self.copilotState = copilotState
        self.linkedPRNumber = linkedPRNumber
        self.linkedIssueNumber = linkedIssueNumber
        self.notificationThreadID = notificationThreadID
        self.snoozeExpiredAt = snoozeExpiredAt
    }
}

package enum SignalCategory: String, Codable, Equatable, Sendable {
    case copilot
    case prBlocker
    case review
    case mention
    case prShip
    case assigned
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
