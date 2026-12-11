import Foundation

// MARK: - Modifier Rules (additive boosts & dampeners)

extension RankingRule {
    /// Modifier rules in score-component order. They run after every signal rule, so they can be suppressed by signals.
    static let modifiers: [RankingRule] = [
        // Cross-channel convergence: +6 per extra independent actionable channel, capped at +12.
        RankingRule(.modMultiSource) { facts, _ in
            let channels = independentActionableChannelCount(facts.item)
            guard channels >= 2, let range = RankingSignalID.modMultiSource.weightRange else { return nil }
            return .modifier(
                "Multiple signals (\(channels) sources)",
                delta: min(Double(channels - 1) * range.lowerBound, range.upperBound)
            )
        },
        // Snooze expired within the wake window, so user-scheduled follow-ups actually resurface.
        RankingRule(.modSnoozeWoke) { facts, context in
            let item = facts.item
            guard let wokeAt = item.snoozeExpiredAt ?? context.recentlyExpiredSnoozeDates[item.canonicalID] else {
                return nil
            }
            let elapsed = context.now.timeIntervalSince(wokeAt)
            guard elapsed >= 0 && elapsed <= RankingContext.defaultSnoozeWakeWindow else { return nil }
            return .modifier("Snooze expired", badge: "Snooze expired")
        },
        // Review requests with 150 or fewer changed lines are quick unblocking wins.
        RankingRule(.modSmallPRQuickWin) { facts, _ in
            guard facts.hasReviewRequest,
                let additions = facts.item.prHealth?.additions,
                let deletions = facts.item.prHealth?.deletions,
                additions + deletions <= 150
            else { return nil }
            return .modifier("Quick small PR review")
        },
        RankingRule(.modEpicSubIssue) { facts, _ in
            facts.isEpicSubIssue ? .modifier("Sub-issue of assigned epic", badge: "Epic sub-issue") : nil
        },
        // A security/bounty label or Projects (v2) Status column.
        RankingRule(.modSecurityOrBounty) { facts, _ in
            facts.securityOrBounty.map { .modifier($0.explanation, badge: $0.badgeText) }
        },
        // Skipped while workflows await approval or passing CI means the draft can be marked ready.
        RankingRule(.modDraftPR, suppressedBy: [.prWorkflowsAwaitingApproval, .prDraftReadyForReview]) { facts, _ in
            facts.isDraft ? .modifier("Draft PR") : nil
        },
        // A label or project column such as Backlog, Icebox, or On hold.
        RankingRule(.modParked) { facts, _ in
            facts.parkedMarker.map { .modifier("Parked: \($0)", badge: "Parked") }
        },
        // Open "blocked by" issues, or a `blocked` label or project column.
        RankingRule(.modBlocked) { facts, _ in
            facts.blockedMarker.map { .modifier($0, badge: "Blocked") }
        },
        // Never applied to Copilot cloud agent tasks or PRs stalled on workflow approval.
        RankingRule(.modBotAuthor, suppressedBy: [.prWorkflowsAwaitingApproval]) { facts, _ in
            facts.item.isAuthorBot && facts.item.copilotState == nil ? .modifier("Bot-authored") : nil
        },
        // Waiting on someone else's reply, unless the user has a blocker, a ready PR, or a Copilot action.
        RankingRule(
            .modSelfLastActor,
            suppressedBy: signalIDs(in: .prBlocker).union(signalIDs(in: .copilot))
                .union([.prAuthoredReadyToMerge, .prDraftReadyForReview])
        ) { facts, _ in
            facts.item.lastActivityByCurrentUser ? .modifier("Waiting on reply") : nil
        },
        // Someone else's PR whose CI is failing, unless the user was directly mentioned.
        RankingRule(.modReviewCIFailing) { facts, _ in
            guard facts.hasReviewRequest, !facts.isUserPR,
                case .known(.failing) = facts.item.prHealth?.checksState,
                !facts.item.sources.contains(.directMention)
            else { return nil }
            return .modifier("Author's CI is failing")
        },
    ]

    private static func independentActionableChannelCount(_ item: TaskItem) -> Int {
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
