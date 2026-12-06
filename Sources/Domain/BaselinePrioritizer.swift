import Foundation

/// Baseline deterministic prioritizer enforcing scope, snooze/skip filtering, and recency ordering.
/// Replaced/extended by the full max-primary + bounded-additive engine in Step 3.
public struct BaselineTaskPrioritizer: TaskPrioritizing {
    public init() {}

    public func rank(
        items: [TaskItem],
        context: RankingContext,
        policy: RankingPolicy
    ) -> [RankedTask] {
        assertNotMainThread()

        // Deduplicate by canonicalID merging sources and newest timestamps.
        var merged: [TaskCanonicalID: TaskItem] = [:]
        for item in items {
            guard context.scope.matches(repoOwner: item.repoOwner) else { continue }
            guard !context.snoozedIDs.contains(item.canonicalID) else { continue }
            guard !context.skippedIDs.contains(item.canonicalID) else { continue }
            guard item.isOpen || item.notificationThreadID != nil else { continue }

            if let existing = merged[item.canonicalID] {
                merged[item.canonicalID] = merge(existing, with: item)
            } else {
                merged[item.canonicalID] = item
            }
        }

        let ranked = merged.values.map { item -> RankedTask in
            let score = baselineScore(for: item)
            let reason = baselineReason(for: item)
            return RankedTask(
                item: item,
                deterministicScore: score,
                finalScore: score,
                components: [
                    ScoreComponent(
                        signalID: reason.signalID,
                        delta: score,
                        explanation: reason.badgeText,
                        category: .assigned
                    ),
                ],
                reasons: [reason]
            )
        }

        return ranked.sorted { lhs, rhs in
            if abs(lhs.finalScore - rhs.finalScore) > 0.001 {
                return lhs.finalScore > rhs.finalScore
            }
            if lhs.item.updatedAt != rhs.item.updatedAt {
                return lhs.item.updatedAt > rhs.item.updatedAt
            }
            return lhs.item.canonicalID < rhs.item.canonicalID
        }
    }

    private func merge(_ lhs: TaskItem, with rhs: TaskItem) -> TaskItem {
        let newer = rhs.updatedAt >= lhs.updatedAt ? rhs : lhs
        let kind: TaskKind = (lhs.kind == .pullRequest || rhs.kind == .pullRequest) ? .pullRequest : newer.kind
        return TaskItem(
            canonicalID: lhs.canonicalID,
            repoOwner: newer.repoOwner,
            repoName: newer.repoName,
            kind: kind,
            number: newer.number ?? lhs.number ?? rhs.number,
            title: newer.title,
            url: newer.url,
            authorLogin: lhs.kind == .pullRequest ? lhs.authorLogin : newer.authorLogin,
            isAuthorBot: lhs.isAuthorBot && rhs.isAuthorBot,
            sources: lhs.sources.union(rhs.sources),
            isOpen: lhs.isOpen || rhs.isOpen,
            updatedAt: max(lhs.updatedAt, rhs.updatedAt),
            lastHumanActivityAt: [lhs.lastHumanActivityAt, rhs.lastHumanActivityAt].compactMap { $0 }.max(),
            lastActivityByCurrentUser: newer.lastActivityByCurrentUser,
            prHealth: rhs.prHealth ?? lhs.prHealth,
            copilotState: rhs.copilotState ?? lhs.copilotState,
            linkedPRNumber: rhs.linkedPRNumber ?? lhs.linkedPRNumber,
            linkedIssueNumber: rhs.linkedIssueNumber ?? lhs.linkedIssueNumber,
            notificationThreadID: rhs.notificationThreadID ?? lhs.notificationThreadID,
            snoozeExpiredAt: rhs.snoozeExpiredAt ?? lhs.snoozeExpiredAt
        )
    }

    private func baselineScore(for item: TaskItem) -> Double {
        if item.copilotState == .waitingForUser { return 95 }
        if item.prHealth?.mergeableState == .known(.conflicting) { return 90 }
        if case .known(.failing) = item.prHealth?.checksState { return 85 }
        if item.prHealth?.reviewDecision == .known(.changesRequested) { return 80 }
        if item.sources.contains(.reviewRequestedDirectly) { return 75 }
        if item.sources.contains(.directMention) { return 65 }
        if item.sources.contains(.assignedIssue) { return 50 }
        return 35
    }

    private func baselineReason(for item: TaskItem) -> RankingReason {
        if item.copilotState == .waitingForUser {
            return RankingReason(badgeText: "Copilot waiting for you", severity: .critical, signalID: "copilot.waiting_for_user")
        }
        if item.prHealth?.mergeableState == .known(.conflicting) {
            return RankingReason(badgeText: "Merge conflict", severity: .critical, signalID: "pr.authored.merge_conflict")
        }
        if case .known(.failing(let count)) = item.prHealth?.checksState {
            return RankingReason(badgeText: "\(count) checks failing", severity: .critical, signalID: "pr.authored.ci_failing")
        }
        if item.sources.contains(.reviewRequestedDirectly) {
            return RankingReason(badgeText: "Review requested", severity: .high, signalID: "pr.review_requested.direct")
        }
        if item.sources.contains(.directMention) {
            return RankingReason(badgeText: "Direct mention", severity: .high, signalID: "mention.direct")
        }
        return RankingReason(badgeText: "Needs attention", severity: .normal, signalID: "baseline.default")
    }
}
