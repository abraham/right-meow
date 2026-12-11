import Foundation

// MARK: - Stage 3: Eligibility Gate (scope, deferrals & actionability)

extension RuleBasedPrioritizer {
    func isEligible(_ facts: TaskFacts, context: RankingContext, policy: RankingPolicy) -> Bool {
        let item = facts.item
        guard context.scope.matches(repoOwner: item.repoOwner) else { return false }
        guard !context.snoozedIDs.contains(item.canonicalID) else { return false }
        guard !context.skippedIDs.contains(item.canonicalID) else { return false }

        // Drop closed/merged items unless an unread notification explicitly requires attention.
        if !item.isOpen && item.notificationThreadID == nil {
            return false
        }

        // Drop non-actionable standalone Copilot sessions (queued, in_progress, cancelled).
        if item.kind == .copilotSession,
            let state = item.copilotState,
            state == .queued || state == .inProgress || state == .cancelled
        {
            return false
        }

        // If draft PRs are excluded by policy, drop quiet drafts with no direct mention or active blocker.
        if !policy.includeDraftPRs,
            facts.isDraft,
            !item.sources.contains(.directMention),
            !facts.prHealthShowsBlocker
        {
            return false
        }

        return true
    }
}
