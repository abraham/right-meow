public import Foundation
public import Domain

public struct UIErrorDisplay: Equatable, Sendable {
    public let title: String
    public let message: String

    public init(title: String, message: String) {
        self.title = title
        self.message = message
    }
}

public struct FocusCardSnapshot: Identifiable, Equatable, Sendable {
    public let id: TaskCanonicalID
    public let kindLabel: String
    public let repositoryFullName: String
    public let title: String
    public let url: URL
    public let reasons: [RankingReason]
    public let sourceLabels: [String]
    public let hasUnreadNotification: Bool

    public init(
        id: TaskCanonicalID,
        kindLabel: String,
        repositoryFullName: String,
        title: String,
        url: URL,
        reasons: [RankingReason],
        sourceLabels: [String],
        hasUnreadNotification: Bool
    ) {
        self.id = id
        self.kindLabel = kindLabel
        self.repositoryFullName = repositoryFullName
        self.title = title
        self.url = url
        self.reasons = reasons
        self.sourceLabels = sourceLabels
        self.hasUnreadNotification = hasUnreadNotification
    }
}

public struct FocusQueueSnapshot: Equatable, Sendable {
    public let scopeTitle: String
    public let focusedCard: FocusCardSnapshot?
    public let totalQueuedCount: Int
    public let nextUpSummary: String?
    public let snoozedCount: Int

    public var isEmpty: Bool { focusedCard == nil }

    public init(
        scopeTitle: String,
        focusedCard: FocusCardSnapshot?,
        totalQueuedCount: Int,
        nextUpSummary: String?,
        snoozedCount: Int
    ) {
        self.scopeTitle = scopeTitle
        self.focusedCard = focusedCard
        self.totalQueuedCount = totalQueuedCount
        self.nextUpSummary = nextUpSummary
        self.snoozedCount = snoozedCount
    }
}

public struct ActivityEntrySnapshot: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestampText: String
    public let categoryLabel: String
    public let latencyText: String?
    public let summary: String
    public let outcome: ActivityOutcome
    public let redactedDetails: String?

    public init(
        id: UUID,
        timestampText: String,
        categoryLabel: String,
        latencyText: String?,
        summary: String,
        outcome: ActivityOutcome,
        redactedDetails: String?
    ) {
        self.id = id
        self.timestampText = timestampText
        self.categoryLabel = categoryLabel
        self.latencyText = latencyText
        self.summary = summary
        self.outcome = outcome
        self.redactedDetails = redactedDetails
    }
}

public struct ActivityLogSnapshot: Equatable, Sendable {
    public let isVisible: Bool
    public let filter: ActivityFilter
    public let entries: [ActivityEntrySnapshot]
    public let maxEntries: Int

    public init(
        isVisible: Bool = false,
        filter: ActivityFilter = .all,
        entries: [ActivityEntrySnapshot] = [],
        maxEntries: Int = 500
    ) {
        self.isVisible = isVisible
        self.filter = filter
        self.entries = entries
        self.maxEntries = maxEntries
    }
}

public struct AppDisplaySnapshot: Equatable, Sendable {
    public let auth: AuthState
    public let activeScope: WorkspaceScope?
    public let workspaces: [WorkspaceSummary]
    public let workspaceState: AsyncState<FocusQueueSnapshot, UIErrorDisplay>
    public let actionState: ActionState
    public let activityLog: ActivityLogSnapshot

    public static let initial = Self(
        auth: .unknown,
        activeScope: nil,
        workspaces: [],
        workspaceState: .initial,
        actionState: .idle,
        activityLog: ActivityLogSnapshot()
    )

    public init(
        auth: AuthState,
        activeScope: WorkspaceScope?,
        workspaces: [WorkspaceSummary],
        workspaceState: AsyncState<FocusQueueSnapshot, UIErrorDisplay>,
        actionState: ActionState,
        activityLog: ActivityLogSnapshot
    ) {
        self.auth = auth
        self.activeScope = activeScope
        self.workspaces = workspaces
        self.workspaceState = workspaceState
        self.actionState = actionState
        self.activityLog = activityLog
    }
}

/// Strictly non-@MainActor builder producing pre-formatted, Equatable snapshots for UI rendering.
public struct DisplaySnapshotBuilder: Sendable {
    public init() {}

    public func buildFocusQueue(
        scope: WorkspaceScope,
        rankedTasks: [RankedTask],
        snoozedCount: Int
    ) -> FocusQueueSnapshot {
        assertNotMainThread()
        let focusedCard = rankedTasks.first.map(buildCard)
        let nextUpSummary = rankedTasks.dropFirst().first.map { next in
            "\(kindBadge(for: next.item)) (\(next.item.repoOwner)/\(next.item.repoName))"
        }
        return FocusQueueSnapshot(
            scopeTitle: scope.displayTitle,
            focusedCard: focusedCard,
            totalQueuedCount: rankedTasks.count,
            nextUpSummary: nextUpSummary,
            snoozedCount: snoozedCount
        )
    }

    public func buildActivityLog(
        isVisible: Bool,
        filter: ActivityFilter,
        entries: [ActivityEntry],
        maxEntries: Int
    ) -> ActivityLogSnapshot {
        assertNotMainThread()
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let mapped = entries.map { entry in
            ActivityEntrySnapshot(
                id: entry.id,
                timestampText: formatter.string(from: entry.timestamp),
                categoryLabel: entry.httpStatus.map { "\(entry.category.rawValue.uppercased()) \($0)" }
                    ?? entry.category.rawValue.uppercased(),
                latencyText: entry.durationMilliseconds.map { "\($0)ms" },
                summary: entry.summary,
                outcome: entry.outcome,
                redactedDetails: entry.redactedDetails
            )
        }
        return ActivityLogSnapshot(
            isVisible: isVisible,
            filter: filter,
            entries: mapped,
            maxEntries: maxEntries
        )
    }

    private func buildCard(from ranked: RankedTask) -> FocusCardSnapshot {
        let item = ranked.item
        return FocusCardSnapshot(
            id: item.canonicalID,
            kindLabel: kindBadge(for: item),
            repositoryFullName: "\(item.repoOwner)/\(item.repoName)",
            title: item.title,
            url: item.url,
            reasons: Array(ranked.reasons.prefix(3)),
            sourceLabels: item.sources.map(sourceLabel).sorted(),
            hasUnreadNotification: item.notificationThreadID != nil
        )
    }

    private func kindBadge(for item: TaskItem) -> String {
        switch item.kind {
        case .pullRequest:
            item.number.map { "PR #\($0)" } ?? "PR"
        case .issue:
            item.number.map { "ISSUE #\($0)" } ?? "ISSUE"
        case .copilotSession:
            "COPILOT SESSION"
        case .notificationOnly:
            "NOTIFICATION"
        }
    }

    private func sourceLabel(for source: TaskSource) -> String {
        switch source {
        case .assignedIssue: "Assigned Issue"
        case .authoredPR: "Authored PR"
        case .assignedPR: "Assigned PR"
        case .reviewRequestedDirectly: "Direct Review"
        case .reviewRequestedViaTeam(let slug): "Team Review (\(slug))"
        case .directMention: "Direct Mention"
        case .unreadNotification: "Unread Notification"
        case .copilotAgentTask: "Copilot Session"
        }
    }
}
