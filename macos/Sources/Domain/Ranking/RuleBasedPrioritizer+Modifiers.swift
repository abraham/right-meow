import Foundation

// MARK: - Stage 5: Modifiers & Time Dynamics

extension RuleBasedPrioritizer {
    struct ModifierMatch {
        let component: ScoreComponent
        let reason: RankingReason?
        let isDampener: Bool
    }

    func evaluateModifiers(
        facts: TaskFacts,
        context: RankingContext,
        policy: RankingPolicy
    ) -> [ModifierMatch] {
        let item = facts.item
        var result: [ModifierMatch] = []

        func appendModifier(
            _ signalID: RankingSignalID,
            rawDelta: Double? = nil,
            explanation: String,
            badgeText: String? = nil
        ) {
            guard let definition = signalID.definition else {
                assertionFailure("Modifier \(signalID.rawValue) has no definition")
                return
            }
            let baseDelta = rawDelta ?? signalID.baseWeight
            let scaledDelta = baseDelta * policy.multiplier(for: signalID)
            let component = ScoreComponent(
                signalID: signalID,
                delta: scaledDelta,
                explanation: explanation,
                category: definition.category
            )
            let reason = badgeText.map {
                RankingReason(badgeText: $0, severity: definition.severity, signalID: signalID)
            }
            result.append(ModifierMatch(component: component, reason: reason, isDampener: scaledDelta < 0))
        }

        // 1. Multi-source convergence (+6 per extra independent actionable channel, cap +12)
        let independentChannels = countIndependentActionableChannels(item)
        if independentChannels >= 2 {
            let range = RankingSignalID.modMultiSource.weightRange ?? 6...12
            let bonus = min(Double(independentChannels - 1) * range.lowerBound, range.upperBound)
            appendModifier(
                .modMultiSource,
                rawDelta: bonus,
                explanation: "Multiple signals (\(independentChannels) sources)"
            )
        }

        // 2. Snooze wake bump (+15 within 2 hours of expiration)
        if let wokeAt = item.snoozeExpiredAt ?? context.recentlyExpiredSnoozeDates[item.canonicalID] {
            let elapsed = context.now.timeIntervalSince(wokeAt)
            if elapsed >= 0 && elapsed <= RankingContext.defaultSnoozeWakeWindow {
                appendModifier(.modSnoozeWoke, explanation: "Snooze expired", badgeText: "Snooze expired")
            }
        }

        // 3. Small PR quick-win (+8 for review requests <= 150 lines changed)
        if facts.reviewRequest != nil,
            let add = item.prHealth?.additions,
            let del = item.prHealth?.deletions,
            (add + del) <= 150
        {
            appendModifier(.modSmallPRQuickWin, explanation: "Quick small PR review")
        }

        // 4. Sub-issue of an open epic assigned to the user (+10)
        if facts.isEpicSubIssue {
            appendModifier(.modEpicSubIssue, explanation: "Sub-issue of assigned epic", badgeText: "Epic sub-issue")
        }

        // 5. Security or bounty boost (+25): a security/bounty label or Projects (v2) Status column
        if let securityOrBounty = facts.securityOrBounty {
            appendModifier(
                .modSecurityOrBounty,
                explanation: securityOrBounty.explanation,
                badgeText: securityOrBounty.badgeText
            )
        }

        // 6. Draft PR dampener (-35; skipped when CI is passing and ready to mark ready, or workflows await approval)
        if facts.isDraft && !facts.isAwaitingWorkflowApproval && !facts.isDraftReadyForReview {
            appendModifier(.modDraftPR, explanation: "Draft PR")
        }

        // 7. Parked-work dampener (-30): a label or project column such as Backlog, Icebox, or On hold
        if let marker = facts.parkedMarker {
            appendModifier(.modParked, explanation: "Parked: \(marker)", badgeText: "Parked")
        }

        // 8. Blocked-work dampener (-30): open "blocked by" issues, or a `blocked` label or project column
        if let marker = facts.blockedMarker {
            appendModifier(.modBlocked, explanation: marker, badgeText: "Blocked")
        }

        // 9. Bot author dampener (-20, never applied to Copilot cloud agent tasks or PRs awaiting workflow approval)
        if item.isAuthorBot && item.copilotState == nil && !facts.isAwaitingWorkflowApproval {
            appendModifier(.modBotAuthor, explanation: "Bot-authored")
        }

        // 10. Self-last-actor dampener (-25 when waiting on someone else with no active blocker/Copilot action)
        if item.lastActivityByCurrentUser
            && !facts.hasPRBlocker
            && !facts.isReadyToMerge
            && !facts.isDraftReadyForReview
            && !facts.hasActionableCopilot
        {
            appendModifier(.modSelfLastActor, explanation: "Waiting on reply")
        }

        // 11. Review requested on someone else's PR whose CI is failing (-15 unless directly mentioned)
        if facts.reviewRequest != nil,
            !facts.isUserPR,
            case .known(.failing) = item.prHealth?.checksState,
            !item.sources.contains(.directMention)
        {
            appendModifier(.modReviewCIFailing, explanation: "Author's CI is failing")
        }

        return result
    }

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
        if facts.isOpenNonDraftReviewRequest && age > 172_800 {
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

    private func countIndependentActionableChannels(_ item: TaskItem) -> Int {
        var channels = Set<String>()
        for source in item.sources {
            switch source {
            case .authoredPR, .assignedPR: channels.insert("pr_owner")
            case .assignedIssue: channels.insert("issue_owner")
            case .reviewRequestedDirectly, .reviewRequestedViaTeam: channels.insert("review")
            case .directMention: channels.insert("mention")
            case .unreadNotification: channels.insert("notification")
            case .copilotAgentTask: channels.insert("copilot")
            case .ownedRepository: break
            }
        }
        return channels.count
    }
}
