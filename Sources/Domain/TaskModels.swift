public import Foundation

public struct TaskCanonicalID: Codable, Equatable, Hashable, Comparable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum TaskKind: String, Codable, Equatable, Hashable, Sendable {
    case pullRequest
    case issue
    case copilotSession
    case notificationOnly
}

public enum NotificationReason: String, Codable, Equatable, Hashable, Sendable {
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

public enum TaskSource: Codable, Equatable, Hashable, Sendable {
    case assignedIssue
    case authoredPR
    case assignedPR
    case reviewRequestedDirectly
    case reviewRequestedViaTeam(teamSlug: String)
    case directMention
    case unreadNotification(reason: NotificationReason)
    case copilotAgentTask(taskID: String)
}

public enum SignalAvailability<Value: Equatable & Sendable>: Equatable, Sendable {
    case known(Value)
    case unknown(reason: String)
}

public enum MergeableState: String, Codable, Equatable, Sendable {
    case clean
    case conflicting
    case behind
    case blocked
}

public enum ChecksRollup: Equatable, Sendable {
    case passing
    case failing(count: Int)
    case pending
}

public enum ReviewDecision: String, Codable, Equatable, Sendable {
    case approved
    case changesRequested
    case reviewRequired
}

public struct PRHealth: Equatable, Sendable {
    public let isDraft: Bool
    public let mergeableState: SignalAvailability<MergeableState>
    public let checksState: SignalAvailability<ChecksRollup>
    public let reviewDecision: SignalAvailability<ReviewDecision>
    public let hasUnresolvedReviewThreads: SignalAvailability<Bool>
    public let additions: Int?
    public let deletions: Int?

    public init(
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

public enum CopilotSessionState: String, Codable, Equatable, Sendable {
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

public struct TaskItem: Identifiable, Equatable, Sendable {
    public var id: TaskCanonicalID { canonicalID }
    public let canonicalID: TaskCanonicalID
    public let repoOwner: String
    public let repoName: String
    public let kind: TaskKind
    public let number: Int?
    public let title: String
    public let url: URL
    public let authorLogin: String
    public let isAuthorBot: Bool
    public let sources: Set<TaskSource>
    public let isOpen: Bool
    public let updatedAt: Date
    public let lastHumanActivityAt: Date?
    public let lastActivityByCurrentUser: Bool
    public let prHealth: PRHealth?
    public let copilotState: CopilotSessionState?
    public let linkedPRNumber: Int?
    public let linkedIssueNumber: Int?
    public let notificationThreadID: String?
    public let snoozeExpiredAt: Date?

    public init(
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

public enum SignalCategory: String, Codable, Equatable, Sendable {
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

public struct ScoreComponent: Equatable, Sendable {
    public let signalID: String
    public let delta: Double
    public let explanation: String
    public let category: SignalCategory

    public init(signalID: String, delta: Double, explanation: String, category: SignalCategory) {
        self.signalID = signalID
        self.delta = delta
        self.explanation = explanation
        self.category = category
    }
}

public enum ReasonSeverity: String, Codable, Equatable, Sendable {
    case critical
    case high
    case normal
    case info
}

public struct RankingReason: Equatable, Sendable {
    public let badgeText: String
    public let severity: ReasonSeverity
    public let signalID: String

    public init(badgeText: String, severity: ReasonSeverity, signalID: String) {
        self.badgeText = badgeText
        self.severity = severity
        self.signalID = signalID
    }
}

public struct RankedTask: Identifiable, Equatable, Sendable {
    public var id: TaskCanonicalID { item.canonicalID }
    public let item: TaskItem
    public let deterministicScore: Double
    public let finalScore: Double
    public let components: [ScoreComponent]
    public let reasons: [RankingReason]
    public let aiAnnotation: AIAnnotation?

    public init(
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

public enum RankingPreset: String, Codable, Equatable, CaseIterable, Sendable {
    case balanced
    case unblockTeam
    case shipMyPRs
    case inboxTriage
}

public struct RankingPolicy: Codable, Equatable, Sendable {
    public var preset: RankingPreset
    public var prioritizePRBlockers: Bool
    public var prioritizeCopilotSessions: Bool
    public var boostMentionsAndReviews: Bool
    public var includeDraftPRs: Bool

    public static let balanced = Self(
        preset: .balanced,
        prioritizePRBlockers: true,
        prioritizeCopilotSessions: true,
        boostMentionsAndReviews: true,
        includeDraftPRs: true
    )

    public init(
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

public struct RankingContext: Equatable, Sendable {
    public let currentUserLogin: String
    public let scope: WorkspaceScope
    public let now: Date
    public let snoozedIDs: Set<TaskCanonicalID>
    public let skippedIDs: Set<TaskCanonicalID>

    public init(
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

public protocol TaskPrioritizing: Sendable {
    func rank(
        items: [TaskItem],
        context: RankingContext,
        policy: RankingPolicy
    ) -> [RankedTask]
}
