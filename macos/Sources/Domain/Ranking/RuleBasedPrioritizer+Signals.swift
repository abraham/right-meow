import Foundation

// MARK: - Stage 4: Typed Per-Channel Signal Extractors

extension RuleBasedPrioritizer {
    struct SignalMatch {
        let signalID: RankingSignalID
        let weight: Double
        let badgeText: String
        let severity: ReasonSeverity
        let category: SignalCategory
    }

    /// Matched signals ordered by resolved weight (then ID), so the first one is the primary signal.
    func extractSignals(from facts: TaskFacts, policy: RankingPolicy) -> [SignalMatch] {
        var signals: [SignalMatch] = []
        func append(_ signalID: RankingSignalID, badgeText: String) {
            guard let definition = signalID.definition else {
                assertionFailure("Signal \(signalID.rawValue) has no definition")
                return
            }
            signals.append(
                SignalMatch(
                    signalID: signalID,
                    weight: Self.resolvedSignalWeight(for: signalID, policy: policy),
                    badgeText: badgeText,
                    severity: definition.severity,
                    category: definition.category
                )
            )
        }

        appendCopilotSignals(facts, append)
        appendPRSignals(facts, append)
        appendReviewSignals(facts, append)
        appendMentionSignals(facts, append)
        appendOwnershipSignals(facts, append)
        appendRepositorySignals(facts, append)
        appendNotificationSignals(facts, append)

        signals.sort { lhs, rhs in
            let lWeight = RankedTaskComparator.scoreKey(lhs.weight)
            let rWeight = RankedTaskComparator.scoreKey(rhs.weight)
            if lWeight != rWeight {
                return lWeight > rWeight
            }
            return lhs.signalID < rhs.signalID
        }
        return signals
    }

    private typealias AppendSignal = (_ signalID: RankingSignalID, _ badgeText: String) -> Void

    private func appendCopilotSignals(_ facts: TaskFacts, _ append: AppendSignal) {
        switch facts.item.copilotState {
        case .waitingForUser:
            append(.copilotWaitingForUser, "Copilot waiting for you")
        case .completed:
            append(.copilotCompletedReview, "Copilot ready for review")
        case .failed, .timedOut:
            append(.copilotFailed, "Copilot task failed")
        case .queued, .inProgress, .idle, .cancelled, .unknown, nil:
            break
        }
    }

    private func appendPRSignals(_ facts: TaskFacts, _ append: AppendSignal) {
        guard let pr = facts.pr else { return }
        if pr.isAwaitingWorkflowApproval {
            let count = pr.workflowsAwaitingApproval
            append(
                .prWorkflowsAwaitingApproval,
                count == 1 ? "1 workflow awaiting approval" : "\(count) workflows awaiting approval"
            )
        }
        if pr.hasMergeConflict {
            append(.prAuthoredMergeConflict, "Merge conflict")
        }
        if let count = pr.failingCheckCount {
            append(.prAuthoredCIFailing, count == 1 ? "1 check failing" : "\(count) checks failing")
        }
        if pr.hasChangesRequested {
            append(.prAuthoredChangesRequested, "Changes requested")
        }
        if pr.hasUnresolvedThreads {
            append(.prAuthoredUnresolvedThreads, "Unresolved comments")
        }
        if pr.isReadyToMerge {
            append(.prAuthoredReadyToMerge, "Ready to merge")
        }
        if pr.isDraftReadyForReview {
            append(.prDraftReadyForReview, "Draft CI passing")
        }
    }

    private func appendReviewSignals(_ facts: TaskFacts, _ append: AppendSignal) {
        guard facts.item.kind == .pullRequest, facts.item.isOpen, !facts.isDraft else { return }
        switch facts.reviewRequest {
        case .direct: append(.prReviewRequestedDirect, "Review requested")
        case .team: append(.prReviewRequestedTeam, "Team review requested")
        case nil: break
        }
    }

    private func appendMentionSignals(_ facts: TaskFacts, _ append: AppendSignal) {
        guard facts.item.sources.contains(.directMention), !facts.item.lastActivityByCurrentUser else { return }
        append(.mentionDirect, "Direct mention")
    }

    private func appendOwnershipSignals(_ facts: TaskFacts, _ append: AppendSignal) {
        let item = facts.item
        guard item.isOpen else { return }
        if item.kind == .issue, item.sources.contains(.assignedIssue) {
            append(.issueAssigned, "Assigned to you")
        }
        guard item.kind == .pullRequest else { return }
        if item.sources.contains(.assignedPR), !facts.hasPRBlocker, !facts.isDraftReadyForReview {
            append(.prAssignedOpen, "Assigned PR")
        } else if !facts.isDraft,
            item.sources.contains(.authoredPR),
            !facts.hasPRBlocker,
            !facts.isReadyToMerge,
            !item.sources.contains(.ownedRepository)
        {
            append(.prAuthoredOpen, "Authored PR")
        }
    }

    private func appendRepositorySignals(_ facts: TaskFacts, _ append: AppendSignal) {
        let item = facts.item
        guard item.isOpen, item.sources.contains(.ownedRepository) else { return }
        if item.kind == .pullRequest,
            !facts.hasPRBlocker,
            !facts.isReadyToMerge,
            !facts.isDraftReadyForReview,
            facts.reviewRequest == nil,
            !item.sources.contains(.assignedPR)
        {
            append(.repoOpenPR, "Open PR")
        } else if item.kind == .issue, !item.sources.contains(.assignedIssue) {
            append(.repoOpenIssue, "Open issue")
        }
    }

    private func appendNotificationSignals(_ facts: TaskFacts, _ append: AppendSignal) {
        let notifReasons: [NotificationReason] = facts.item.sources.compactMap { source in
            if case .unreadNotification(let reason) = source { return reason }
            return nil
        }
        guard !notifReasons.isEmpty else { return }
        let highValueReasons: Set<NotificationReason> = [
            .author, .comment, .ciActivity, .assign, .mention, .reviewRequested,
        ]
        if notifReasons.contains(where: { highValueReasons.contains($0) }) {
            append(.notifUnreadAuthorOrComment, "Unread activity")
        } else {
            append(.notifUnreadSubscribed, "Subscribed update")
        }
    }
}
