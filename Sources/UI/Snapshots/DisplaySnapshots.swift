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

public struct ContextBulletSnapshot: Identifiable, Equatable, Sendable {
    public let id: String
    public let symbolName: String
    public let plainText: String
    public let markdownText: AttributedString?
    public let tone: ReasonSeverity

    public init(
        id: String,
        symbolName: String,
        plainText: String,
        markdownText: AttributedString? = nil,
        tone: ReasonSeverity = .info
    ) {
        self.id = id
        self.symbolName = symbolName
        self.plainText = plainText
        self.markdownText = markdownText
        self.tone = tone
    }
}

public struct FocusedTaskDetailInput: Equatable, Sendable {
    public let headRefName: String?
    public let baseRefName: String?
    public let failingCheckNames: [String]
    public let latestCommentAuthor: String?
    public let latestCommentBody: String?
    public let latestCommentUpdatedAt: Date?
    public let bodyMarkdown: String?
    public let authorAvatarData: Data?

    public init(
        headRefName: String? = nil,
        baseRefName: String? = nil,
        failingCheckNames: [String] = [],
        latestCommentAuthor: String? = nil,
        latestCommentBody: String? = nil,
        latestCommentUpdatedAt: Date? = nil,
        bodyMarkdown: String? = nil,
        authorAvatarData: Data? = nil
    ) {
        self.headRefName = headRefName
        self.baseRefName = baseRefName
        self.failingCheckNames = failingCheckNames
        self.latestCommentAuthor = latestCommentAuthor
        self.latestCommentBody = latestCommentBody
        self.latestCommentUpdatedAt = latestCommentUpdatedAt
        self.bodyMarkdown = bodyMarkdown
        self.authorAvatarData = authorAvatarData
    }
}

public struct FocusCardSnapshot: Identifiable, Equatable, Sendable {
    public let id: TaskCanonicalID
    public let kind: TaskKind
    public let kindLabel: String
    public let repositoryFullName: String
    public let number: Int?
    public let title: String
    public let url: URL
    public let isOpen: Bool
    public let isDraft: Bool
    public let relativeUpdatedText: String
    public let diffSummary: String?
    public let failingChecksSummary: String?
    public let copilotState: CopilotSessionState?
    public let reasons: [RankingReason]
    public let contextBullets: [ContextBulletSnapshot]
    public let markdownSnippet: AttributedString?
    public let sourceLabels: [String]
    public let hasUnreadNotification: Bool
    public let authorAvatar: DecodedAvatar?
    public let aiRationale: String?

    public init(
        id: TaskCanonicalID,
        kind: TaskKind = .issue,
        kindLabel: String,
        repositoryFullName: String,
        number: Int? = nil,
        title: String,
        url: URL,
        isOpen: Bool = true,
        isDraft: Bool = false,
        relativeUpdatedText: String = "",
        diffSummary: String? = nil,
        failingChecksSummary: String? = nil,
        copilotState: CopilotSessionState? = nil,
        reasons: [RankingReason],
        contextBullets: [ContextBulletSnapshot] = [],
        markdownSnippet: AttributedString? = nil,
        sourceLabels: [String],
        hasUnreadNotification: Bool,
        authorAvatar: DecodedAvatar? = nil,
        aiRationale: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.kindLabel = kindLabel
        self.repositoryFullName = repositoryFullName
        self.number = number
        self.title = title
        self.url = url
        self.isOpen = isOpen
        self.isDraft = isDraft
        self.relativeUpdatedText = relativeUpdatedText
        self.diffSummary = diffSummary
        self.failingChecksSummary = failingChecksSummary
        self.copilotState = copilotState
        self.reasons = reasons
        self.contextBullets = contextBullets
        self.markdownSnippet = markdownSnippet
        self.sourceLabels = sourceLabels
        self.hasUnreadNotification = hasUnreadNotification
        self.authorAvatar = authorAvatar
        self.aiRationale = aiRationale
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
    public let totalEntryCount: Int
    public let warningOrErrorCount: Int
    public let maxEntries: Int

    public init(
        isVisible: Bool = false,
        filter: ActivityFilter = .all,
        entries: [ActivityEntrySnapshot] = [],
        totalEntryCount: Int? = nil,
        warningOrErrorCount: Int = 0,
        maxEntries: Int = 500
    ) {
        self.isVisible = isVisible
        self.filter = filter
        self.entries = entries
        self.totalEntryCount = totalEntryCount ?? entries.count
        self.warningOrErrorCount = warningOrErrorCount
        self.maxEntries = maxEntries
    }
}

public struct SnoozedTaskInput: Equatable, Sendable {
    public let id: TaskCanonicalID
    public let title: String
    public let scopeTitle: String
    public let snoozedUntil: Date

    public init(id: TaskCanonicalID, title: String, scopeTitle: String, snoozedUntil: Date) {
        self.id = id
        self.title = title
        self.scopeTitle = scopeTitle
        self.snoozedUntil = snoozedUntil
    }
}

public struct AppDisplaySnapshot: Equatable, Sendable {
    public let auth: AuthState
    public let activeScope: WorkspaceScope?
    public let workspaces: [WorkspaceSummary]
    public let workspaceState: AsyncState<FocusQueueSnapshot, UIErrorDisplay>
    public let actionState: ActionState
    public let activityLog: ActivityLogSnapshot
    public let preferences: AppPreferences
    public let snoozedItems: [SnoozedItemDisplay]

    public static let initial = Self(
        auth: .unknown,
        activeScope: nil,
        workspaces: [],
        workspaceState: .initial,
        actionState: .idle,
        activityLog: ActivityLogSnapshot(),
        preferences: .default,
        snoozedItems: []
    )

    public init(
        auth: AuthState,
        activeScope: WorkspaceScope?,
        workspaces: [WorkspaceSummary],
        workspaceState: AsyncState<FocusQueueSnapshot, UIErrorDisplay>,
        actionState: ActionState,
        activityLog: ActivityLogSnapshot,
        preferences: AppPreferences = .default,
        snoozedItems: [SnoozedItemDisplay] = []
    ) {
        self.auth = auth
        self.activeScope = activeScope
        self.workspaces = workspaces
        self.workspaceState = workspaceState
        self.actionState = actionState
        self.activityLog = activityLog
        self.preferences = preferences
        self.snoozedItems = snoozedItems
    }
}

/// Strictly non-@MainActor builder producing pre-formatted, Equatable snapshots for UI rendering.
public struct DisplaySnapshotBuilder: Sendable {
    public init() {}

    public func buildFocusQueue(
        scope: WorkspaceScope,
        rankedTasks: [RankedTask],
        snoozedCount: Int,
        focusedDetail: FocusedTaskDetailInput? = nil,
        now: Date = Date()
    ) -> FocusQueueSnapshot {
        assertNotMainThread()
        let focusedCard = rankedTasks.first.map { buildCard(from: $0, detail: focusedDetail, now: now) }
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
        totalEntryCount: Int? = nil,
        warningOrErrorCount: Int = 0,
        maxEntries: Int
    ) -> ActivityLogSnapshot {
        assertNotMainThread()
        let calendar = Calendar.current
        let mapped = entries.map { entry in
            ActivityEntrySnapshot(
                id: entry.id,
                timestampText: formatActivityTimestamp(entry.timestamp, calendar: calendar),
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
            totalEntryCount: totalEntryCount ?? mapped.count,
            warningOrErrorCount: warningOrErrorCount,
            maxEntries: maxEntries
        )
    }

    public func buildSnoozedItems(
        _ inputs: [SnoozedTaskInput],
        now: Date = Date()
    ) -> [SnoozedItemDisplay] {
        assertNotMainThread()
        return inputs
            .sorted { $0.snoozedUntil < $1.snoozedUntil }
            .map { input in
                SnoozedItemDisplay(
                    id: input.id,
                    title: input.title,
                    scopeTitle: input.scopeTitle,
                    remainingText: formatRemainingTime(until: input.snoozedUntil, relativeTo: now)
                )
            }
    }

    // MARK: - Off-Main Formatting Helpers

    public func formatActivityTimestamp(_ date: Date, calendar: Calendar = .current) -> String {
        assertNotMainThread()
        let comps = calendar.dateComponents([.hour, .minute, .second], from: date)
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0
        return "\(Self.twoDigits(hour)):\(Self.twoDigits(minute)):\(Self.twoDigits(second))"
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    public func formatRemainingTime(until target: Date, relativeTo now: Date) -> String {
        assertNotMainThread()
        let seconds = Int(max(target.timeIntervalSince(now), 0))
        if seconds < 60 { return "<1m" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        if hours < 24 {
            return remainingMinutes > 0 ? "\(hours)h \(remainingMinutes)m" : "\(hours)h"
        }
        let days = hours / 24
        let remainingHours = hours % 24
        return remainingHours > 0 ? "\(days)d \(remainingHours)h" : "\(days)d"
    }

    public func formatRelativeTime(_ date: Date, relativeTo now: Date) -> String {
        assertNotMainThread()
        let seconds = Int(max(now.timeIntervalSince(date), 0))
        if seconds < 5 { return "just now" }
        if seconds < 60 { return "\(seconds)s ago" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        let days = hours / 24
        return "\(days)d ago"
    }

    public func formatDiffSummary(additions: Int?, deletions: Int?) -> String? {
        assertNotMainThread()
        guard let additions, let deletions else { return nil }
        return "+\(additions) / -\(deletions)"
    }

    public func formatFailingChecksSummary(_ names: [String]) -> String? {
        assertNotMainThread()
        guard !names.isEmpty else { return nil }
        if names.count <= 3 {
            return names.joined(separator: ", ")
        }
        let head = names.prefix(3).joined(separator: ", ")
        return "\(head) +\(names.count - 3) more"
    }

    public func parseMarkdownSnippet(_ raw: String, maxLength: Int = 500) -> AttributedString {
        assertNotMainThread()
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let clipped: String
        if normalized.count > maxLength {
            clipped = String(normalized.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        } else {
            clipped = normalized
        }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let parsed = try? AttributedString(markdown: clipped, options: options) {
            return parsed
        }
        return AttributedString(clipped)
    }

    private func buildCard(
        from ranked: RankedTask,
        detail: FocusedTaskDetailInput?,
        now: Date
    ) -> FocusCardSnapshot {
        let item = ranked.item
        let relativeTime = formatRelativeTime(item.lastHumanActivityAt ?? item.updatedAt, relativeTo: now)
        let diff = formatDiffSummary(additions: item.prHealth?.additions, deletions: item.prHealth?.deletions)
        let failingChecks = formatFailingChecksSummary(detail?.failingCheckNames ?? [])
        let sourceLabels = item.sources.map(sourceLabel).sorted()

        var bullets: [ContextBulletSnapshot] = []
        if let head = detail?.headRefName, let base = detail?.baseRefName {
            let suffix = diff.map { "  (\($0))" } ?? ""
            bullets.append(ContextBulletSnapshot(
                id: "branch",
                symbolName: "arrow.triangle.branch",
                plainText: "Branch: \(head) → \(base)\(suffix)",
                tone: .info
            ))
        } else if let diff {
            bullets.append(ContextBulletSnapshot(
                id: "diff",
                symbolName: "plusminus",
                plainText: "Changes: \(diff)",
                tone: .info
            ))
        }

        if let failingChecks {
            bullets.append(ContextBulletSnapshot(
                id: "failing-checks",
                symbolName: "xmark.octagon.fill",
                plainText: "Failing: \(failingChecks)",
                tone: .critical
            ))
        }

        if let copilotState = item.copilotState {
            bullets.append(ContextBulletSnapshot(
                id: "copilot-state",
                symbolName: "sparkles",
                plainText: "Copilot state: \(copilotState.rawValue) (updated \(relativeTime))",
                tone: copilotState == .waitingForUser ? .critical : .high
            ))
        }

        if let commentAuthor = detail?.latestCommentAuthor,
           let commentBody = detail?.latestCommentBody,
           !commentBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let commentAge = detail?.latestCommentUpdatedAt.map { " (\(formatRelativeTime($0, relativeTo: now)))" } ?? ""
            let prefix = "@\(commentAuthor)\(commentAge): "
            let parsedComment = parseMarkdownSnippet(prefix + commentBody, maxLength: 220)
            bullets.append(ContextBulletSnapshot(
                id: "latest-comment",
                symbolName: "text.bubble",
                plainText: prefix + commentBody,
                markdownText: parsedComment,
                tone: .normal
            ))
        }

        if !sourceLabels.isEmpty {
            bullets.append(ContextBulletSnapshot(
                id: "sources",
                symbolName: "tray.full",
                plainText: "Sources: \(sourceLabels.joined(separator: " · "))",
                tone: .info
            ))
        }

        let markdownSnippet = detail?.bodyMarkdown
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            .map { parseMarkdownSnippet($0, maxLength: 420) }

        let decodedAvatar = detail?.authorAvatarData.flatMap { AvatarImageDecoder.decodeDownsampled(from: $0, maxPixelSize: 64) }

        return FocusCardSnapshot(
            id: item.canonicalID,
            kind: item.kind,
            kindLabel: kindBadge(for: item),
            repositoryFullName: "\(item.repoOwner)/\(item.repoName)",
            number: item.number,
            title: item.title,
            url: item.url,
            isOpen: item.isOpen,
            isDraft: item.prHealth?.isDraft ?? false,
            relativeUpdatedText: relativeTime,
            diffSummary: diff,
            failingChecksSummary: failingChecks,
            copilotState: item.copilotState,
            reasons: Array(ranked.reasons.prefix(3)),
            contextBullets: bullets,
            markdownSnippet: markdownSnippet,
            sourceLabels: sourceLabels,
            hasUnreadNotification: item.notificationThreadID != nil,
            authorAvatar: decodedAvatar,
            aiRationale: ranked.aiAnnotation?.rationale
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
