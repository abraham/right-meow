import Foundation

// MARK: - Stage 4: Typed Per-Channel Signal Extractors & Shared Facts

extension RuleBasedPrioritizer {
    struct SignalMatch {
        let signalID: RankingSignalID
        let weight: Double
        let badgeText: String
        let severity: ReasonSeverity
        let category: SignalCategory
    }

    /// Precomputed per-item facts shared cleanly across signal extraction, modifiers, and time dynamics.
    struct EvaluatedFacts {
        let item: TaskItem
        let isUserPR: Bool
        let isDraft: Bool
        let hasDirectReview: Bool
        let hasTeamReview: Bool
        let matchedPRBlocker: Bool
        let matchedWorkflowApproval: Bool
        let matchedReadyToMerge: Bool
        let matchedDraftReadyForReview: Bool
        let isEpicSubIssue: Bool
        let securityOrBounty: SecurityOrBountyMatch?

        var isOpenNonDraftReviewRequest: Bool {
            (hasDirectReview || hasTeamReview) && item.kind == .pullRequest && !isDraft
        }
    }

    func extractSignals(
        for item: TaskItem,
        context: RankingContext,
        policy: RankingPolicy,
        epicHierarchy: EpicHierarchyIndex
    ) -> (signals: [SignalMatch], facts: EvaluatedFacts) {
        let isUserPR = isAuthoredOrAssignedPR(item, currentUserLogin: context.currentUserLogin)
        let isDraft = item.prHealth?.isDraft ?? false
        let hasDirectReview = item.sources.contains(.reviewRequestedDirectly)
        let hasTeamReview = item.sources.contains {
            if case .reviewRequestedViaTeam = $0 { return true }
            return false
        }

        var signals: [SignalMatch] = []
        extractCopilotSignals(for: item, policy: policy, into: &signals)

        let prFlags = extractPRSignals(
            for: item,
            isUserPR: isUserPR,
            isDraft: isDraft,
            policy: policy,
            into: &signals
        )

        extractReviewSignals(
            for: item,
            isDraft: isDraft,
            hasDirectReview: hasDirectReview,
            hasTeamReview: hasTeamReview,
            policy: policy,
            into: &signals
        )
        extractMentionSignals(for: item, policy: policy, into: &signals)
        extractOwnershipSignals(
            for: item,
            isDraft: isDraft,
            matchedPRBlocker: prFlags.matchedPRBlocker,
            matchedReadyToMerge: prFlags.matchedReadyToMerge,
            matchedDraftReadyForReview: prFlags.matchedDraftReadyForReview,
            policy: policy,
            into: &signals
        )
        extractRepositorySignals(
            for: item,
            matchedPRBlocker: prFlags.matchedPRBlocker,
            matchedReadyToMerge: prFlags.matchedReadyToMerge,
            matchedDraftReadyForReview: prFlags.matchedDraftReadyForReview,
            hasDirectReview: hasDirectReview,
            hasTeamReview: hasTeamReview,
            policy: policy,
            into: &signals
        )
        extractNotificationSignals(for: item, policy: policy, into: &signals)

        signals.sort { lhs, rhs in
            let lWeight = RankedTaskComparator.scoreKey(lhs.weight)
            let rWeight = RankedTaskComparator.scoreKey(rhs.weight)
            if lWeight != rWeight {
                return lWeight > rWeight
            }
            return lhs.signalID < rhs.signalID
        }

        let facts = EvaluatedFacts(
            item: item,
            isUserPR: isUserPR,
            isDraft: isDraft,
            hasDirectReview: hasDirectReview,
            hasTeamReview: hasTeamReview,
            matchedPRBlocker: prFlags.matchedPRBlocker,
            matchedWorkflowApproval: prFlags.matchedWorkflowApproval,
            matchedReadyToMerge: prFlags.matchedReadyToMerge,
            matchedDraftReadyForReview: prFlags.matchedDraftReadyForReview,
            isEpicSubIssue: epicHierarchy.isSubIssueOfAssignedEpic(item),
            securityOrBounty: Self.securityOrBountyMarker(for: item)
        )
        return (signals, facts)
    }

    private struct PRSignalFlags {
        var matchedPRBlocker = false
        var matchedWorkflowApproval = false
        var matchedReadyToMerge = false
        var matchedDraftReadyForReview = false
    }

    private func appendSignal(
        _ signalID: RankingSignalID,
        badgeText: String,
        severity: ReasonSeverity,
        category: SignalCategory,
        policy: RankingPolicy,
        into signals: inout [SignalMatch]
    ) {
        signals.append(
            SignalMatch(
                signalID: signalID,
                weight: Self.resolvedSignalWeight(for: signalID, policy: policy),
                badgeText: badgeText,
                severity: severity,
                category: category
            )
        )
    }

    private func extractCopilotSignals(
        for item: TaskItem,
        policy: RankingPolicy,
        into signals: inout [SignalMatch]
    ) {
        guard let copilotState = item.copilotState else { return }
        switch copilotState {
        case .waitingForUser:
            appendSignal(
                .copilotWaitingForUser,
                badgeText: "Copilot waiting for you",
                severity: .critical,
                category: .copilot,
                policy: policy,
                into: &signals
            )
        case .completed:
            appendSignal(
                .copilotCompletedReview,
                badgeText: "Copilot ready for review",
                severity: .high,
                category: .copilot,
                policy: policy,
                into: &signals
            )
        case .failed, .timedOut:
            appendSignal(
                .copilotFailed,
                badgeText: "Copilot task failed",
                severity: .high,
                category: .copilot,
                policy: policy,
                into: &signals
            )
        case .queued, .inProgress, .idle, .cancelled, .unknown:
            break
        }
    }

    private func extractPRSignals(
        for item: TaskItem,
        isUserPR: Bool,
        isDraft: Bool,
        policy: RankingPolicy,
        into signals: inout [SignalMatch]
    ) -> PRSignalFlags {
        var flags = PRSignalFlags()
        guard item.kind == .pullRequest, item.isOpen, let health = item.prHealth else {
            return flags
        }

        if health.workflowsAwaitingApprovalCount > 0 {
            flags.matchedWorkflowApproval = true
            flags.matchedPRBlocker = true
            let count = health.workflowsAwaitingApprovalCount
            let label = count == 1 ? "1 workflow awaiting approval" : "\(count) workflows awaiting approval"
            appendSignal(
                .prWorkflowsAwaitingApproval,
                badgeText: label,
                severity: .critical,
                category: .prBlocker,
                policy: policy,
                into: &signals
            )
        }

        if isUserPR {
            if health.mergeableState == .known(.conflicting) {
                flags.matchedPRBlocker = true
                appendSignal(
                    .prAuthoredMergeConflict,
                    badgeText: "Merge conflict",
                    severity: .critical,
                    category: .prBlocker,
                    policy: policy,
                    into: &signals
                )
            }
            if case .known(.failing(let count)) = health.checksState {
                flags.matchedPRBlocker = true
                let label = count == 1 ? "1 check failing" : "\(count) checks failing"
                appendSignal(
                    .prAuthoredCIFailing,
                    badgeText: label,
                    severity: .critical,
                    category: .prBlocker,
                    policy: policy,
                    into: &signals
                )
            }
            if health.reviewDecision == .known(.changesRequested) {
                flags.matchedPRBlocker = true
                appendSignal(
                    .prAuthoredChangesRequested,
                    badgeText: "Changes requested",
                    severity: .high,
                    category: .prBlocker,
                    policy: policy,
                    into: &signals
                )
            } else if health.hasUnresolvedReviewThreads == .known(true) {
                flags.matchedPRBlocker = true
                appendSignal(
                    .prAuthoredUnresolvedThreads,
                    badgeText: "Unresolved comments",
                    severity: .high,
                    category: .prBlocker,
                    policy: policy,
                    into: &signals
                )
            }
            if !isDraft,
                health.reviewDecision == .known(.approved),
                health.mergeableState == .known(.clean),
                health.checksState == .known(.passing),
                health.hasUnresolvedReviewThreads != .known(true)
            {
                flags.matchedReadyToMerge = true
                appendSignal(
                    .prAuthoredReadyToMerge,
                    badgeText: "Ready to merge",
                    severity: .high,
                    category: .prShip,
                    policy: policy,
                    into: &signals
                )
            }
        }

        if isDraft,
            health.checksState == .known(.passing),
            health.mergeableState != .known(.conflicting),
            health.reviewDecision != .known(.changesRequested),
            health.hasUnresolvedReviewThreads != .known(true),
            !flags.matchedWorkflowApproval,
            item.copilotState != .queued && item.copilotState != .inProgress,
            isUserPR || item.copilotState != nil || item.sources.contains(.ownedRepository)
        {
            flags.matchedDraftReadyForReview = true
            appendSignal(
                .prDraftReadyForReview,
                badgeText: "Draft CI passing",
                severity: .high,
                category: .prShip,
                policy: policy,
                into: &signals
            )
        }

        return flags
    }

    private func extractReviewSignals(
        for item: TaskItem,
        isDraft: Bool,
        hasDirectReview: Bool,
        hasTeamReview: Bool,
        policy: RankingPolicy,
        into signals: inout [SignalMatch]
    ) {
        guard item.kind == .pullRequest, item.isOpen, !isDraft else { return }
        if hasDirectReview {
            appendSignal(
                .prReviewRequestedDirect,
                badgeText: "Review requested",
                severity: .high,
                category: .review,
                policy: policy,
                into: &signals
            )
        } else if hasTeamReview {
            appendSignal(
                .prReviewRequestedTeam,
                badgeText: "Team review requested",
                severity: .normal,
                category: .review,
                policy: policy,
                into: &signals
            )
        }
    }

    private func extractMentionSignals(
        for item: TaskItem,
        policy: RankingPolicy,
        into signals: inout [SignalMatch]
    ) {
        guard item.sources.contains(.directMention), !item.lastActivityByCurrentUser else { return }
        appendSignal(
            .mentionDirect,
            badgeText: "Direct mention",
            severity: .high,
            category: .mention,
            policy: policy,
            into: &signals
        )
    }

    private func extractOwnershipSignals(
        for item: TaskItem,
        isDraft: Bool,
        matchedPRBlocker: Bool,
        matchedReadyToMerge: Bool,
        matchedDraftReadyForReview: Bool,
        policy: RankingPolicy,
        into signals: inout [SignalMatch]
    ) {
        guard item.isOpen else { return }
        if item.kind == .issue, item.sources.contains(.assignedIssue) {
            appendSignal(
                .issueAssigned,
                badgeText: "Assigned to you",
                severity: .normal,
                category: .assigned,
                policy: policy,
                into: &signals
            )
        }
        if item.kind == .pullRequest,
            item.sources.contains(.assignedPR),
            !matchedPRBlocker,
            !matchedDraftReadyForReview
        {
            appendSignal(
                .prAssignedOpen,
                badgeText: "Assigned PR",
                severity: .normal,
                category: .assigned,
                policy: policy,
                into: &signals
            )
        } else if item.kind == .pullRequest,
            !isDraft,
            item.sources.contains(.authoredPR),
            !matchedPRBlocker,
            !matchedReadyToMerge,
            !item.sources.contains(.ownedRepository)
        {
            appendSignal(
                .prAuthoredOpen,
                badgeText: "Authored PR",
                severity: .info,
                category: .prShip,
                policy: policy,
                into: &signals
            )
        }
    }

    private func extractRepositorySignals(
        for item: TaskItem,
        matchedPRBlocker: Bool,
        matchedReadyToMerge: Bool,
        matchedDraftReadyForReview: Bool,
        hasDirectReview: Bool,
        hasTeamReview: Bool,
        policy: RankingPolicy,
        into signals: inout [SignalMatch]
    ) {
        guard item.isOpen, item.sources.contains(.ownedRepository) else { return }
        if item.kind == .pullRequest,
            !matchedPRBlocker,
            !matchedReadyToMerge,
            !matchedDraftReadyForReview,
            !hasDirectReview,
            !hasTeamReview,
            !item.sources.contains(.assignedPR)
        {
            appendSignal(
                .repoOpenPR,
                badgeText: "Open PR",
                severity: .normal,
                category: .repository,
                policy: policy,
                into: &signals
            )
        } else if item.kind == .issue, !item.sources.contains(.assignedIssue) {
            appendSignal(
                .repoOpenIssue,
                badgeText: "Open issue",
                severity: .normal,
                category: .repository,
                policy: policy,
                into: &signals
            )
        }
    }

    private func extractNotificationSignals(
        for item: TaskItem,
        policy: RankingPolicy,
        into signals: inout [SignalMatch]
    ) {
        let notifReasons: [NotificationReason] = item.sources.compactMap { source in
            if case .unreadNotification(let reason) = source { return reason }
            return nil
        }
        guard !notifReasons.isEmpty else { return }
        let highValueReasons: Set<NotificationReason> = [
            .author, .comment, .ciActivity, .assign, .mention, .reviewRequested,
        ]
        if notifReasons.contains(where: { highValueReasons.contains($0) }) {
            appendSignal(
                .notifUnreadAuthorOrComment,
                badgeText: "Unread activity",
                severity: .normal,
                category: .notification,
                policy: policy,
                into: &signals
            )
        } else {
            appendSignal(
                .notifUnreadSubscribed,
                badgeText: "Subscribed update",
                severity: .info,
                category: .notification,
                policy: policy,
                into: &signals
            )
        }
    }
}
