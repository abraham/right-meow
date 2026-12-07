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
    case ownedRepository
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
    /// GitHub Actions workflow runs on the head commit awaiting maintainer approval
    /// (`conclusion == ACTION_REQUIRED`) when the viewer has write access to approve them.
    package let workflowsAwaitingApprovalCount: Int

    package init(
        isDraft: Bool,
        mergeableState: SignalAvailability<MergeableState>,
        checksState: SignalAvailability<ChecksRollup>,
        reviewDecision: SignalAvailability<ReviewDecision>,
        hasUnresolvedReviewThreads: SignalAvailability<Bool>,
        additions: Int? = nil,
        deletions: Int? = nil,
        workflowsAwaitingApprovalCount: Int = 0
    ) {
        self.isDraft = isDraft
        self.mergeableState = mergeableState
        self.checksState = checksState
        self.reviewDecision = reviewDecision
        self.hasUnresolvedReviewThreads = hasUnresolvedReviewThreads
        self.additions = additions
        self.deletions = deletions
        self.workflowsAwaitingApprovalCount = workflowsAwaitingApprovalCount
    }
}

package struct IssueMetadata: Equatable, Sendable {
    package let labels: [String]
    package let issueType: String?
    /// Ordered ancestor chain from immediate parent to root (`[parent, grandparent, ...]`).
    package let ancestorIssueIDs: [TaskCanonicalID]
    /// Open issues this issue is marked "blocked by" (GitHub issue dependencies); closed blockers don't count.
    package let openBlockerCount: Int

    package var parentIssueID: TaskCanonicalID? { ancestorIssueIDs.first }

    package var isEpic: Bool {
        if let issueType, issueType.caseInsensitiveCompare("epic") == .orderedSame {
            return true
        }
        return labels.contains { $0.caseInsensitiveCompare("epic") == .orderedSame }
    }

    package init(
        labels: [String] = [],
        issueType: String? = nil,
        ancestorIssueIDs: [TaskCanonicalID] = [],
        openBlockerCount: Int = 0
    ) {
        self.labels = labels
        self.issueType = issueType
        self.ancestorIssueIDs = ancestorIssueIDs
        self.openBlockerCount = openBlockerCount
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

/// Board signals shared by issues and PRs: labels and GitHub Projects (v2) `Status` column values.
/// `projectStatuses` stays empty when the token can't read projects.
package struct WorkflowMetadata: Equatable, Sendable {
    package let labels: [String]
    package let projectStatuses: [String]

    package init(labels: [String] = [], projectStatuses: [String] = []) {
        self.labels = labels
        self.projectStatuses = projectStatuses
    }
}

package enum TaskInitiatorRole: String, Codable, Equatable, Sendable {
    case reviewRequested
    case assigned
    case changesRequested
    case mentioned
}

package struct TaskActor: Equatable, Sendable {
    package let login: String
    package let avatarURL: URL?

    package init(login: String, avatarURL: URL? = nil) {
        self.login = login
        self.avatarURL = avatarURL
    }
}

package struct TaskInitiator: Equatable, Sendable {
    package let role: TaskInitiatorRole
    package let actor: TaskActor

    package init(role: TaskInitiatorRole, actor: TaskActor) {
        self.role = role
        self.actor = actor
    }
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
    package let authorAvatarURL: URL?
    package let isAuthorBot: Bool
    package let sources: Set<TaskSource>
    package let isOpen: Bool
    package let updatedAt: Date
    package let lastHumanActivityAt: Date?
    package let lastActivityByCurrentUser: Bool
    package let prHealth: PRHealth?
    package let issueMetadata: IssueMetadata?
    package let workflow: WorkflowMetadata?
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
        authorAvatarURL: URL? = nil,
        isAuthorBot: Bool = false,
        sources: Set<TaskSource>,
        isOpen: Bool = true,
        updatedAt: Date,
        lastHumanActivityAt: Date? = nil,
        lastActivityByCurrentUser: Bool = false,
        prHealth: PRHealth? = nil,
        issueMetadata: IssueMetadata? = nil,
        workflow: WorkflowMetadata? = nil,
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
        self.authorAvatarURL = authorAvatarURL
        self.isAuthorBot = isAuthorBot
        self.sources = sources
        self.isOpen = isOpen
        self.updatedAt = updatedAt
        self.lastHumanActivityAt = lastHumanActivityAt
        self.lastActivityByCurrentUser = lastActivityByCurrentUser
        self.prHealth = prHealth
        self.issueMetadata = issueMetadata
        self.workflow = workflow
        self.copilotState = copilotState
        self.linkedPRNumber = linkedPRNumber
        self.linkedIssueNumber = linkedIssueNumber
        self.notificationThreadID = notificationThreadID
        self.snoozeExpiredAt = snoozeExpiredAt
    }
}
