package import Domain
package import Foundation

package struct UIErrorDisplay: Equatable, Sendable {
    package let title: String
    package let message: String

    package init(title: String, message: String) {
        self.title = title
        self.message = message
    }
}

package struct ContextBulletSnapshot: Identifiable, Equatable, Sendable {
    package let id: String
    package let symbolName: String
    package let plainText: String
    package let markdownText: AttributedString?
    package let tone: ReasonSeverity

    package init(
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

package struct TaskPersonSnapshot: Equatable, Sendable {
    package let login: String
    package let avatar: DecodedAvatar?

    package init(login: String, avatar: DecodedAvatar? = nil) {
        self.login = login
        self.avatar = avatar
    }
}

package struct TaskInitiatorSnapshot: Equatable, Sendable {
    package let roleLabel: String
    package let person: TaskPersonSnapshot

    package init(roleLabel: String, person: TaskPersonSnapshot) {
        self.roleLabel = roleLabel
        self.person = person
    }
}

package struct FocusedTaskDetailInput: Equatable, Sendable {
    package let headRefName: String?
    package let baseRefName: String?
    package let failingCheckNames: [String]
    package let mergeableState: SignalAvailability<MergeableState>?
    package let latestCommentAuthor: String?
    package let latestCommentBody: String?
    package let latestCommentUpdatedAt: Date?
    package let bodyMarkdown: String?
    package let authorLogin: String?
    package let authorAvatarData: Data?
    package let initiatorRole: TaskInitiatorRole?
    package let initiatorLogin: String?
    package let initiatorAvatarData: Data?

    package init(
        headRefName: String? = nil,
        baseRefName: String? = nil,
        failingCheckNames: [String] = [],
        mergeableState: SignalAvailability<MergeableState>? = nil,
        latestCommentAuthor: String? = nil,
        latestCommentBody: String? = nil,
        latestCommentUpdatedAt: Date? = nil,
        bodyMarkdown: String? = nil,
        authorLogin: String? = nil,
        authorAvatarData: Data? = nil,
        initiatorRole: TaskInitiatorRole? = nil,
        initiatorLogin: String? = nil,
        initiatorAvatarData: Data? = nil
    ) {
        self.headRefName = headRefName
        self.baseRefName = baseRefName
        self.failingCheckNames = failingCheckNames
        self.mergeableState = mergeableState
        self.latestCommentAuthor = latestCommentAuthor
        self.latestCommentBody = latestCommentBody
        self.latestCommentUpdatedAt = latestCommentUpdatedAt
        self.bodyMarkdown = bodyMarkdown
        self.authorLogin = authorLogin
        self.authorAvatarData = authorAvatarData
        self.initiatorRole = initiatorRole
        self.initiatorLogin = initiatorLogin
        self.initiatorAvatarData = initiatorAvatarData
    }
}

package struct ScoreComponentSnapshot: Identifiable, Equatable, Sendable {
    package let id: String
    package let explanation: String
    package let deltaText: String
    package let isPositive: Bool

    package init(id: String, explanation: String, deltaText: String, isPositive: Bool) {
        self.id = id
        self.explanation = explanation
        self.deltaText = deltaText
        self.isPositive = isPositive
    }
}

package struct ScoreBreakdownSnapshot: Equatable, Sendable {
    package let finalScoreText: String
    package let components: [ScoreComponentSnapshot]

    package init(finalScoreText: String, components: [ScoreComponentSnapshot]) {
        self.finalScoreText = finalScoreText
        self.components = components
    }
}

package struct FocusCardSnapshot: Identifiable, Equatable, Sendable {
    package let id: TaskCanonicalID
    package let kind: TaskKind
    package let kindLabel: String
    package let repositoryFullName: String
    package let number: Int?
    package let title: String
    package let url: URL
    package let isOpen: Bool
    package let isDraft: Bool
    /// GitHub reports the PR can merge right now (`mergeStateStatus` CLEAN): open, not a draft, no conflicts, and
    /// branch protection satisfied.
    package let canMerge: Bool
    /// GitHub Actions workflow runs on the head commit awaiting maintainer approval when the viewer can approve them.
    package let workflowsAwaitingApprovalCount: Int
    package var canApproveWorkflows: Bool {
        kind == .pullRequest && isOpen && workflowsAwaitingApprovalCount > 0
    }
    package let relativeUpdatedText: String
    package let diffSummary: String?
    package let failingChecksSummary: String?
    package let copilotState: CopilotSessionState?
    package let reasons: [RankingReason]
    /// Urgency across every matched signal, including ones without a visible reason badge.
    package let urgency: FocusUrgencyTier
    package let contextBullets: [ContextBulletSnapshot]
    package let markdownSnippet: AttributedString?
    package let sourceLabels: [String]
    package let hasUnreadNotification: Bool
    package let author: TaskPersonSnapshot?
    package let initiator: TaskInitiatorSnapshot?
    package var authorAvatar: DecodedAvatar? { author?.avatar }
    package let aiRationale: String?
    package let scoreBreakdown: ScoreBreakdownSnapshot?

    package init(
        id: TaskCanonicalID,
        kind: TaskKind = .issue,
        kindLabel: String,
        repositoryFullName: String,
        number: Int? = nil,
        title: String,
        url: URL,
        isOpen: Bool = true,
        isDraft: Bool = false,
        canMerge: Bool = false,
        workflowsAwaitingApprovalCount: Int = 0,
        relativeUpdatedText: String = "",
        diffSummary: String? = nil,
        failingChecksSummary: String? = nil,
        copilotState: CopilotSessionState? = nil,
        reasons: [RankingReason],
        urgency: FocusUrgencyTier = .standard,
        contextBullets: [ContextBulletSnapshot] = [],
        markdownSnippet: AttributedString? = nil,
        sourceLabels: [String],
        hasUnreadNotification: Bool,
        author: TaskPersonSnapshot? = nil,
        initiator: TaskInitiatorSnapshot? = nil,
        aiRationale: String? = nil,
        scoreBreakdown: ScoreBreakdownSnapshot? = nil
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
        self.canMerge = canMerge
        self.workflowsAwaitingApprovalCount = workflowsAwaitingApprovalCount
        self.relativeUpdatedText = relativeUpdatedText
        self.diffSummary = diffSummary
        self.failingChecksSummary = failingChecksSummary
        self.copilotState = copilotState
        self.reasons = reasons
        self.urgency = urgency
        self.contextBullets = contextBullets
        self.markdownSnippet = markdownSnippet
        self.sourceLabels = sourceLabels
        self.hasUnreadNotification = hasUnreadNotification
        self.author = author
        self.initiator = initiator
        self.aiRationale = aiRationale
        self.scoreBreakdown = scoreBreakdown
    }
}

package struct FocusQueueSnapshot: Equatable, Sendable {
    package let scopeTitle: String
    package let focusedCard: FocusCardSnapshot?
    package let totalQueuedCount: Int
    package let nextUpSummary: String?
    package let snoozedCount: Int
    package let skippedCount: Int

    package var isEmpty: Bool { focusedCard == nil }

    package init(
        scopeTitle: String,
        focusedCard: FocusCardSnapshot?,
        totalQueuedCount: Int,
        nextUpSummary: String?,
        snoozedCount: Int,
        skippedCount: Int = 0
    ) {
        self.scopeTitle = scopeTitle
        self.focusedCard = focusedCard
        self.totalQueuedCount = totalQueuedCount
        self.nextUpSummary = nextUpSummary
        self.snoozedCount = snoozedCount
        self.skippedCount = skippedCount
    }
}

package struct ActivityEntrySnapshot: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let timestampText: String
    package let categoryLabel: String
    package let latencyText: String?
    package let summary: String
    package let outcome: ActivityOutcome
    package let redactedDetails: String?
    package let webURL: URL?

    package init(
        id: UUID,
        timestampText: String,
        categoryLabel: String,
        latencyText: String?,
        summary: String,
        outcome: ActivityOutcome,
        redactedDetails: String?,
        webURL: URL? = nil
    ) {
        self.id = id
        self.timestampText = timestampText
        self.categoryLabel = categoryLabel
        self.latencyText = latencyText
        self.summary = summary
        self.outcome = outcome
        self.redactedDetails = redactedDetails
        self.webURL = webURL
    }
}

package struct ActivityLogSnapshot: Equatable, Sendable {
    package let isVisible: Bool
    package let filter: ActivityFilter
    package let entries: [ActivityEntrySnapshot]
    package let totalEntryCount: Int
    package let warningOrErrorCount: Int
    package let maxEntries: Int

    package init(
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

package struct SnoozedTaskInput: Equatable, Sendable {
    package let id: TaskCanonicalID
    package let title: String
    package let scopeTitle: String
    package let snoozedUntil: Date

    package init(id: TaskCanonicalID, title: String, scopeTitle: String, snoozedUntil: Date) {
        self.id = id
        self.title = title
        self.scopeTitle = scopeTitle
        self.snoozedUntil = snoozedUntil
    }
}

package enum EventStreamIndicatorTone: Equatable, Sendable {
    case live
    case warning
    case idle
    case paused
    case unavailable
}

package enum ActiveEventStreamTone: Equatable, Sendable {
    case connected
    case warning
    case error
    case paused
}

package struct ActiveEventStreamSnapshot: Identifiable, Equatable, Sendable {
    package let id: TaskCanonicalID
    package let referenceLabel: String
    package let title: String
    package let url: URL
    package let isFocusedTask: Bool
    package let tone: ActiveEventStreamTone
    package let statusText: String
    package let detailTooltip: String

    package init(
        id: TaskCanonicalID,
        referenceLabel: String,
        title: String,
        url: URL,
        isFocusedTask: Bool,
        tone: ActiveEventStreamTone,
        statusText: String,
        detailTooltip: String
    ) {
        self.id = id
        self.referenceLabel = referenceLabel
        self.title = title
        self.url = url
        self.isFocusedTask = isFocusedTask
        self.tone = tone
        self.statusText = statusText
        self.detailTooltip = detailTooltip
    }
}

package struct EventStreamsSnapshot: Equatable, Sendable {
    package static let previewDocsURL = URL(string: "https://gh.io/event-streams-docs")!

    package let tone: EventStreamIndicatorTone
    package let badgeText: String?
    package let statusTitle: String
    package let slotSummary: String?
    package let tooltip: String
    package let accessibilityLabel: String
    package let streams: [ActiveEventStreamSnapshot]
    package let emptyMessage: String
    package let limitReached: Bool
    package let canQuickEnable: Bool
    package let docsURL: URL?

    package static let initial = Self(
        tone: .idle,
        badgeText: nil,
        statusTitle: "Event Streams",
        slotSummary: nil,
        tooltip: "GitHub Event Streams status",
        accessibilityLabel: "GitHub Event Streams",
        streams: [],
        emptyMessage: "No open pull requests in this workspace to stream.",
        limitReached: false,
        canQuickEnable: false,
        docsURL: nil
    )

    package init(
        tone: EventStreamIndicatorTone,
        badgeText: String?,
        statusTitle: String,
        slotSummary: String?,
        tooltip: String,
        accessibilityLabel: String,
        streams: [ActiveEventStreamSnapshot],
        emptyMessage: String,
        limitReached: Bool = false,
        canQuickEnable: Bool = false,
        docsURL: URL? = nil
    ) {
        self.tone = tone
        self.badgeText = badgeText
        self.statusTitle = statusTitle
        self.slotSummary = slotSummary
        self.tooltip = tooltip
        self.accessibilityLabel = accessibilityLabel
        self.streams = streams
        self.emptyMessage = emptyMessage
        self.limitReached = limitReached
        self.canQuickEnable = canQuickEnable
        self.docsURL = docsURL
    }
}

package struct AppDisplaySnapshot: Equatable, Sendable {
    package let auth: AuthState
    package let activeScope: WorkspaceScope?
    package let workspaces: [WorkspaceSummary]
    package let workspaceState: AsyncState<FocusQueueSnapshot, UIErrorDisplay>
    package let actionState: ActionState
    package let activityLog: ActivityLogSnapshot
    package let eventStreams: EventStreamsSnapshot
    package let preferences: AppPreferences
    package let snoozedItems: [SnoozedItemDisplay]

    package static let initial = Self(
        auth: .unknown,
        activeScope: nil,
        workspaces: [],
        workspaceState: .initial,
        actionState: .idle,
        activityLog: ActivityLogSnapshot(),
        eventStreams: .initial,
        preferences: .default,
        snoozedItems: []
    )

    package init(
        auth: AuthState,
        activeScope: WorkspaceScope?,
        workspaces: [WorkspaceSummary],
        workspaceState: AsyncState<FocusQueueSnapshot, UIErrorDisplay>,
        actionState: ActionState,
        activityLog: ActivityLogSnapshot,
        eventStreams: EventStreamsSnapshot = .initial,
        preferences: AppPreferences = .default,
        snoozedItems: [SnoozedItemDisplay] = []
    ) {
        self.auth = auth
        self.activeScope = activeScope
        self.workspaces = workspaces
        self.workspaceState = workspaceState
        self.actionState = actionState
        self.activityLog = activityLog
        self.eventStreams = eventStreams
        self.preferences = preferences
        self.snoozedItems = snoozedItems
    }
}

/// Strictly non-@MainActor builder producing pre-formatted, Equatable snapshots for UI rendering.
package struct DisplaySnapshotBuilder: Sendable {
    package init() {}

    package func buildFocusQueue(
        scope: WorkspaceScope,
        rankedTasks: [RankedTask],
        snoozedCount: Int,
        skippedCount: Int = 0,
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
            snoozedCount: snoozedCount,
            skippedCount: skippedCount
        )
    }

    package func buildActivityLog(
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
                redactedDetails: entry.redactedDetails,
                webURL: entry.webURL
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

    package func buildSnoozedItems(
        _ inputs: [SnoozedTaskInput],
        now: Date = Date()
    ) -> [SnoozedItemDisplay] {
        assertNotMainThread()
        return
            inputs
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

    package func formatActivityTimestamp(_ date: Date, calendar: Calendar = .current) -> String {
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

    package func formatRemainingTime(until target: Date, relativeTo now: Date) -> String {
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

    package func formatRelativeTime(_ date: Date, relativeTo now: Date) -> String {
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

    package func formatDiffSummary(additions: Int?, deletions: Int?) -> String? {
        assertNotMainThread()
        guard let additions, let deletions else { return nil }
        return "+\(additions) / -\(deletions)"
    }

    package func formatFailingChecksSummary(_ names: [String]) -> String? {
        assertNotMainThread()
        guard !names.isEmpty else { return nil }
        if names.count <= 3 {
            return names.joined(separator: ", ")
        }
        let head = names.prefix(3).joined(separator: ", ")
        return "\(head) +\(names.count - 3) more"
    }

    package func parseMarkdownSnippet(_ raw: String, maxLength: Int = 500) -> AttributedString {
        assertNotMainThread()
        let normalized =
            raw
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

    /// Prefers the focused PR's fresh REST merge state: work searches leave `mergeStateStatus` unresolved for most PRs.
    static func effectiveMergeableState(item: TaskItem, detail: FocusedTaskDetailInput?)
        -> SignalAvailability<MergeableState>?
    {
        if let detailState = detail?.mergeableState, case .known = detailState {
            return detailState
        }
        return item.prHealth?.mergeableState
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
            bullets.append(
                ContextBulletSnapshot(
                    id: "branch",
                    symbolName: "arrow.triangle.branch",
                    plainText: "Branch: \(head) → \(base)\(suffix)",
                    tone: .info
                ))
        } else if let diff {
            bullets.append(
                ContextBulletSnapshot(
                    id: "diff",
                    symbolName: "plusminus",
                    plainText: "Changes: \(diff)",
                    tone: .info
                ))
        }

        if let failingChecks {
            bullets.append(
                ContextBulletSnapshot(
                    id: "failing-checks",
                    symbolName: "xmark.octagon.fill",
                    plainText: "Failing: \(failingChecks)",
                    tone: .critical
                ))
        }

        if let copilotState = item.copilotState {
            bullets.append(
                ContextBulletSnapshot(
                    id: "copilot-state",
                    symbolName: "sparkles",
                    plainText: "Copilot state: \(copilotState.rawValue) (updated \(relativeTime))",
                    tone: copilotState == .waitingForUser ? .critical : .high
                ))
        }

        if let commentAuthor = detail?.latestCommentAuthor,
            let commentBody = detail?.latestCommentBody,
            !commentBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            let commentAge =
                detail?.latestCommentUpdatedAt.map { " (\(formatRelativeTime($0, relativeTo: now)))" } ?? ""
            let prefix = "@\(commentAuthor)\(commentAge): "
            let parsedComment = parseMarkdownSnippet(prefix + commentBody, maxLength: 220)
            bullets.append(
                ContextBulletSnapshot(
                    id: "latest-comment",
                    symbolName: "text.bubble",
                    plainText: prefix + commentBody,
                    markdownText: parsedComment,
                    tone: .normal
                ))
        }

        if !sourceLabels.isEmpty {
            bullets.append(
                ContextBulletSnapshot(
                    id: "sources",
                    symbolName: "tray.full",
                    plainText: "Sources: \(sourceLabels.joined(separator: " · "))",
                    tone: .info
                ))
        }

        let markdownSnippet = detail?.bodyMarkdown
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            .map { parseMarkdownSnippet($0, maxLength: 420) }

        let decodedAuthorAvatar = detail?.authorAvatarData.flatMap {
            AvatarImageDecoder.decodeDownsampled(from: $0, maxPixelSize: 64)
        }
        let resolvedAuthorLogin = Self.displayAuthorLogin(detailLogin: detail?.authorLogin, fallback: item.authorLogin)
        let authorSnapshot: TaskPersonSnapshot? = resolvedAuthorLogin.map {
            TaskPersonSnapshot(login: $0, avatar: decodedAuthorAvatar)
        }

        let initiatorSnapshot: TaskInitiatorSnapshot? = {
            guard let role = detail?.initiatorRole,
                let login = detail?.initiatorLogin,
                !login.isEmpty
            else {
                return nil
            }
            if let authorLogin = resolvedAuthorLogin,
                authorLogin.caseInsensitiveCompare(login) == .orderedSame
            {
                return nil
            }
            let decodedInitiatorAvatar = detail?.initiatorAvatarData.flatMap {
                AvatarImageDecoder.decodeDownsampled(from: $0, maxPixelSize: 64)
            }
            return TaskInitiatorSnapshot(
                roleLabel: Self.initiatorRoleLabel(for: role),
                person: TaskPersonSnapshot(login: login, avatar: decodedInitiatorAvatar)
            )
        }()

        let scoreBreakdown: ScoreBreakdownSnapshot? =
            ranked.components.isEmpty
            ? nil
            : ScoreBreakdownSnapshot(
                finalScoreText: Self.formatScoreNumber(ranked.finalScore),
                components: ranked.components.enumerated().map { idx, comp in
                    ScoreComponentSnapshot(
                        id: "\(idx):\(comp.signalID.rawValue)",
                        explanation: comp.explanation,
                        deltaText: Self.formatSignedDelta(comp.delta),
                        isPositive: comp.delta >= 0
                    )
                }
            )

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
            canMerge: item.kind == .pullRequest && item.isOpen && item.prHealth?.isDraft == false
                && Self.effectiveMergeableState(item: item, detail: detail) == .known(.clean),
            workflowsAwaitingApprovalCount: item.kind == .pullRequest && item.isOpen
                ? (item.prHealth?.workflowsAwaitingApprovalCount ?? 0) : 0,
            relativeUpdatedText: relativeTime,
            diffSummary: diff,
            failingChecksSummary: failingChecks,
            copilotState: item.copilotState,
            reasons: Array(ranked.reasons.prefix(3)),
            urgency: ranked.urgency,
            contextBullets: bullets,
            markdownSnippet: markdownSnippet,
            sourceLabels: sourceLabels,
            hasUnreadNotification: item.notificationThreadID != nil,
            author: authorSnapshot,
            initiator: initiatorSnapshot,
            aiRationale: ranked.aiAnnotation?.rationale,
            scoreBreakdown: scoreBreakdown
        )
    }

    private static func formatScoreNumber(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if abs(rounded - rounded.rounded()) < 0.05 {
            return "\(Int(rounded.rounded()))"
        }
        return String(format: "%.1f", rounded)
    }

    private static func formatSignedDelta(_ value: Double) -> String {
        let formatted = formatScoreNumber(abs(value))
        return value >= 0 ? "+\(formatted)" : "-\(formatted)"
    }

    private static func displayAuthorLogin(detailLogin: String?, fallback: String) -> String? {
        if let detailLogin, !detailLogin.isEmpty {
            return detailLogin
        }
        let lower = fallback.lowercased()
        if lower.isEmpty || lower == "github" || lower == "unknown" {
            return nil
        }
        return fallback
    }

    private static func initiatorRoleLabel(for role: TaskInitiatorRole) -> String {
        switch role {
        case .reviewRequested: "Review requested by"
        case .assigned: "Assigned by"
        case .changesRequested: "Changes requested by"
        case .mentioned: "Mentioned by"
        }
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
        case .ownedRepository: "Owned Repo"
        }
    }
}
