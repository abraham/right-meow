import Foundation

// MARK: - Signal Rules (max-primary + bounded-additive secondary scoring)

extension RankingRule {
    /// Signal rules in evaluation order: specific signals first, then the fallbacks they suppress.
    static let signals: [RankingRule] =
        copilotSignals + pullRequestSignals + reviewSignals + mentionSignals + ownershipSignals
        + repositorySignals + notificationSignals

    private static let prBlockers = signalIDs(in: .prBlocker)

    private static let copilotSignals: [RankingRule] = [
        RankingRule(.copilotWaitingForUser) { facts, _ in
            facts.item.copilotState == .waitingForUser ? .badge("Copilot waiting for you") : nil
        },
        RankingRule(.copilotCompletedReview) { facts, _ in
            facts.item.copilotState == .completed ? .badge("Copilot ready for review") : nil
        },
        RankingRule(.copilotFailed) { facts, _ in
            let state = facts.item.copilotState
            return state == .failed || state == .timedOut ? .badge("Copilot task failed") : nil
        },
    ]

    private static let pullRequestSignals: [RankingRule] = [
        RankingRule(.prWorkflowsAwaitingApproval) { facts, _ in
            guard let count = facts.pr?.workflowsAwaitingApproval, count > 0 else { return nil }
            return .badge(count == 1 ? "1 workflow awaiting approval" : "\(count) workflows awaiting approval")
        },
        RankingRule(.prAuthoredMergeConflict) { facts, _ in
            facts.pr?.hasMergeConflict == true ? .badge("Merge conflict") : nil
        },
        RankingRule(.prAuthoredCIFailing) { facts, _ in
            guard let count = facts.pr?.failingCheckCount else { return nil }
            return .badge(count == 1 ? "1 check failing" : "\(count) checks failing")
        },
        RankingRule(.prAuthoredChangesRequested) { facts, _ in
            facts.pr?.hasChangesRequested == true ? .badge("Changes requested") : nil
        },
        RankingRule(.prAuthoredUnresolvedThreads, suppressedBy: [.prAuthoredChangesRequested]) { facts, _ in
            facts.pr?.hasUnresolvedThreads == true ? .badge("Unresolved comments") : nil
        },
        RankingRule(.prAuthoredReadyToMerge) { facts, _ in
            facts.pr?.isReadyToMerge == true ? .badge("Ready to merge") : nil
        },
        RankingRule(.prDraftReadyForReview) { facts, _ in
            facts.pr?.isDraftReadyForReview == true ? .badge("Draft CI passing") : nil
        },
    ]

    private static let reviewSignals: [RankingRule] = [
        RankingRule(.prReviewRequestedDirect) { facts, _ in
            facts.isOpenNonDraftPR && facts.hasDirectReviewRequest ? .badge("Review requested") : nil
        },
        RankingRule(.prReviewRequestedTeam, suppressedBy: [.prReviewRequestedDirect]) { facts, _ in
            facts.isOpenNonDraftPR && facts.hasTeamReviewRequest ? .badge("Team review requested") : nil
        },
    ]

    private static let mentionSignals: [RankingRule] = [
        RankingRule(.mentionDirect) { facts, _ in
            facts.item.sources.contains(.directMention) && !facts.item.lastActivityByCurrentUser
                ? .badge("Direct mention") : nil
        }
    ]

    private static let ownershipSignals: [RankingRule] = [
        RankingRule(.issueAssigned) { facts, _ in
            let item = facts.item
            return item.isOpen && item.kind == .issue && item.sources.contains(.assignedIssue)
                ? .badge("Assigned to you") : nil
        },
        RankingRule(.prAssignedOpen, suppressedBy: prBlockers.union([.prDraftReadyForReview])) { facts, _ in
            let item = facts.item
            return item.isOpen && item.kind == .pullRequest && item.sources.contains(.assignedPR)
                ? .badge("Assigned PR") : nil
        },
        RankingRule(
            .prAuthoredOpen,
            suppressedBy: prBlockers.union([.prAuthoredReadyToMerge, .prAssignedOpen])
        ) { facts, _ in
            let item = facts.item
            return facts.isOpenNonDraftPR
                && item.sources.contains(.authoredPR)
                && !item.sources.contains(.ownedRepository)
                ? .badge("Authored PR") : nil
        },
    ]

    private static let repositorySignals: [RankingRule] = [
        RankingRule(
            .repoOpenPR,
            suppressedBy: prBlockers.union([.prAuthoredReadyToMerge, .prDraftReadyForReview, .prAssignedOpen])
        ) { facts, _ in
            let item = facts.item
            // Any review request suppresses it, including on drafts where no review signal fires.
            return item.isOpen && item.kind == .pullRequest && item.sources.contains(.ownedRepository)
                && !facts.hasReviewRequest
                ? .badge("Open PR") : nil
        },
        RankingRule(.repoOpenIssue, suppressedBy: [.issueAssigned]) { facts, _ in
            let item = facts.item
            return item.isOpen && item.kind == .issue && item.sources.contains(.ownedRepository)
                ? .badge("Open issue") : nil
        },
    ]

    private static let highValueNotificationReasons: Set<NotificationReason> = [
        .author, .comment, .ciActivity, .assign, .mention, .reviewRequested,
    ]

    private static let notificationSignals: [RankingRule] = [
        RankingRule(.notifUnreadAuthorOrComment) { facts, _ in
            facts.unreadNotificationReasons.contains { highValueNotificationReasons.contains($0) }
                ? .badge("Unread activity") : nil
        },
        RankingRule(.notifUnreadSubscribed, suppressedBy: [.notifUnreadAuthorOrComment]) { facts, _ in
            facts.unreadNotificationReasons.isEmpty ? nil : .badge("Subscribed update")
        },
    ]
}
