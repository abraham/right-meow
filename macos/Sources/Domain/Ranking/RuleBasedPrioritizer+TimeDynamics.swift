import Foundation

// MARK: - Stage 5: Time Dynamics (recency boost & anti-starvation aging)

extension RuleBasedPrioritizer {
    private static let secondsPerDay: TimeInterval = 86_400

    func evaluateTimeDynamics(
        facts: TaskFacts,
        context: RankingContext,
        primarySignalID: RankingSignalID?,
        policy: RankingPolicy
    ) -> ScoreComponent {
        let item = facts.item
        let referenceDate = item.lastHumanActivityAt ?? item.updatedAt
        let age = max(context.now.timeIntervalSince(referenceDate), 0)

        var total: Double = 0
        var notes: [String] = []

        // 1. Freshness boost
        if let freshness = tuning.freshnessBoosts.first(where: { age <= $0.maxAge }), freshness.points > 0 {
            total += freshness.points
            notes.append("recent")
        }

        // 2. Anti-starvation for overdue review requests
        if facts.hasReviewRequest && item.kind == .pullRequest && !facts.isDraft && age > tuning.overdueReviewAfter {
            let daysOverdue = (age - tuning.overdueReviewAfter) / Self.secondsPerDay
            total += min(daysOverdue * tuning.overdueReviewPointsPerDay, tuning.overdueReviewCap)
            notes.append("overdue review")
        }

        // 3. Stale assigned issue decay, unless directly mentioned
        if item.kind == .issue,
            item.sources.contains(.assignedIssue),
            !item.sources.contains(.directMention),
            age > tuning.staleAssignedIssueAfter
        {
            total -= tuning.staleAssignedIssuePenalty
            notes.append("stale backlog")
        }

        // 4. Passive subscribed notification decay
        if primarySignalID == .notifUnreadSubscribed && age > tuning.passiveNotificationDecayAfter {
            let daysStale = (age - tuning.passiveNotificationDecayAfter) / Self.secondsPerDay
            total -= min(daysStale * tuning.passiveNotificationDecayPerDay, tuning.passiveNotificationDecayCap)
            notes.append("aging notification")
        }

        let bounds = tuning.timeAdjustmentRange
        let clamped = min(max(total, bounds.lowerBound), bounds.upperBound)
        let scaled = clamped * policy.multiplier(for: .timeAdjustment)
        return ScoreComponent(
            signalID: .timeAdjustment,
            delta: scaled,
            explanation: notes.isEmpty ? "Time neutral" : notes.joined(separator: ", "),
            category: RankingSignalID.timeAdjustment.definition?.category ?? .time
        )
    }
}
