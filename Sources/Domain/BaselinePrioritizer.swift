import Foundation

/// Baseline deterministic prioritizer enforcing deduplication, scope, snooze/skip filtering, and ordering.
/// Replaced/extended by the full max-primary + bounded-additive engine in Step 3.
public struct BaselineTaskPrioritizer: TaskPrioritizing {
    private let deduplicator: TaskDeduplicator

    public init(deduplicator: TaskDeduplicator = TaskDeduplicator()) {
        self.deduplicator = deduplicator
    }

    public func rank(
        items: [TaskItem],
        context: RankingContext,
        policy: RankingPolicy
    ) -> [RankedTask] {
        assertNotMainThread()

        let deduplicated = deduplicator.deduplicate(items)
        let eligible = deduplicated.filter { item in
            context.scope.matches(repoOwner: item.repoOwner)
                && !context.snoozedIDs.contains(item.canonicalID)
                && !context.skippedIDs.contains(item.canonicalID)
                && (item.isOpen || item.notificationThreadID != nil)
        }

        let ranked = eligible.map { item -> RankedTask in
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
