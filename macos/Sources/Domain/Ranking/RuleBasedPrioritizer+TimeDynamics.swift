import Foundation

// MARK: - Stage 5: Time Dynamics (recency boost & anti-starvation aging)

extension RuleBasedPrioritizer {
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

        // 1. Freshness boost (0 to +15)
        let freshness: Double
        if age <= 3_600 {
            freshness = 15
        } else if age <= 21_600 {
            freshness = 10
        } else if age <= 86_400 {
            freshness = 5
        } else if age <= 259_200 {
            freshness = 2
        } else {
            freshness = 0
        }
        if freshness > 0 {
            total += freshness
            notes.append("recent")
        }

        // 2. Anti-starvation for overdue review requests (> 48h: +3/day, cap +12)
        if facts.hasReviewRequest && item.kind == .pullRequest && !facts.isDraft && age > 172_800 {
            let daysOverdue = (age - 172_800) / 86_400
            let agingBoost = min(daysOverdue * 3.0, 12.0)
            total += agingBoost
            notes.append("overdue review")
        }

        // 3. Stale assigned issue decay (> 14 days untouched without direct mention: -5)
        if item.kind == .issue,
            item.sources.contains(.assignedIssue),
            !item.sources.contains(.directMention),
            age > 1_209_600
        {
            total -= 5
            notes.append("stale backlog")
        }

        // 4. Passive subscribed notification decay (> 3 days: -3/day down to -15)
        if primarySignalID == .notifUnreadSubscribed && age > 259_200 {
            let daysStale = (age - 259_200) / 86_400
            let decay = min(daysStale * 3.0, 15.0)
            total -= decay
            notes.append("aging notification")
        }

        let bounds = RankingSignalID.timeAdjustment.weightRange ?? (-15)...18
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
