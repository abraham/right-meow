extension RankingSignalID {
    /// Canonical metadata, base weight, and policy wiring for user-configurable deterministic signals
    /// (`nil` for system/AI signals).
    package var definition: RankingSignalDefinition? {
        Self.definitions[self]
    }

    private static let definitions: [Self: RankingSignalDefinition] = Dictionary(
        uniqueKeysWithValues: allCases.compactMap { id in id.makeDefinition().map { (id, $0) } }
    )

    private func makeDefinition() -> RankingSignalDefinition? {
        switch self {
        case .copilotWaitingForUser:
            RankingSignalDefinition(
                id: self,
                title: "Copilot waiting for you",
                detail: "Copilot cloud agent session paused for your input",
                weight: .fixed(95),
                group: .copilot,
                category: .copilot,
                severity: .critical,
                presetBoosts: [.shipMyPRs: 10],
                toggle: .copilotSessions
            )
        case .copilotCompletedReview:
            RankingSignalDefinition(
                id: self,
                title: "Copilot ready for review",
                detail: "Copilot cloud agent finished and is ready to review",
                weight: .fixed(70),
                group: .copilot,
                category: .copilot,
                severity: .high,
                presetBoosts: [.shipMyPRs: 10],
                toggle: .copilotSessions
            )
        case .copilotFailed:
            RankingSignalDefinition(
                id: self,
                title: "Copilot task failed",
                detail: "Copilot cloud agent session failed or timed out",
                weight: .fixed(68),
                group: .copilot,
                category: .copilot,
                severity: .high,
                presetBoosts: [.shipMyPRs: 10],
                toggle: .copilotSessions
            )
        case .prAuthoredMergeConflict:
            RankingSignalDefinition(
                id: self,
                title: "PR merge conflict",
                detail: "Your open PR has merge conflicts",
                weight: .fixed(90),
                group: .pullRequests,
                category: .prBlocker,
                severity: .critical,
                presetBoosts: [.shipMyPRs: 15],
                toggle: .prBlockers
            )
        case .prWorkflowsAwaitingApproval:
            RankingSignalDefinition(
                id: self,
                title: "Workflows awaiting approval",
                detail: "PR commits waiting for maintainer approval to run CI",
                weight: .fixed(88),
                group: .pullRequests,
                category: .prBlocker,
                severity: .critical,
                presetBoosts: [.unblockTeam: 10, .shipMyPRs: 10],
                toggle: .prBlockers
            )
        case .prAuthoredCIFailing:
            RankingSignalDefinition(
                id: self,
                title: "PR failing CI checks",
                detail: "Your open PR has one or more failing checks",
                weight: .fixed(85),
                group: .pullRequests,
                category: .prBlocker,
                severity: .critical,
                presetBoosts: [.shipMyPRs: 15],
                toggle: .prBlockers
            )
        case .prAuthoredChangesRequested:
            RankingSignalDefinition(
                id: self,
                title: "PR changes requested",
                detail: "A reviewer requested changes on your open PR",
                weight: .fixed(80),
                group: .pullRequests,
                category: .prBlocker,
                severity: .high,
                presetBoosts: [.shipMyPRs: 15],
                toggle: .prBlockers
            )
        case .prAuthoredUnresolvedThreads:
            RankingSignalDefinition(
                id: self,
                title: "PR unresolved review comments",
                detail: "Your open PR has unresolved review threads to address",
                weight: .fixed(72),
                group: .pullRequests,
                category: .prBlocker,
                severity: .high,
                presetBoosts: [.shipMyPRs: 15],
                toggle: .prBlockers
            )
        case .prAuthoredReadyToMerge:
            RankingSignalDefinition(
                id: self,
                title: "PR ready to merge",
                detail: "Approved, clean, and passing non-draft PR",
                weight: .fixed(62),
                group: .pullRequests,
                category: .prShip,
                severity: .high,
                presetBoosts: [.shipMyPRs: 15]
            )
        case .prDraftReadyForReview:
            RankingSignalDefinition(
                id: self,
                title: "Draft PR with passing CI",
                detail: "Draft PR whose checks pass so it can be marked ready",
                weight: .fixed(58),
                group: .pullRequests,
                category: .prShip,
                severity: .high,
                presetBoosts: [.shipMyPRs: 15]
            )
        case .prAssignedOpen:
            RankingSignalDefinition(
                id: self,
                title: "Assigned PR",
                detail: "Open PR assigned to you with no active blockers",
                weight: .fixed(42),
                group: .pullRequests,
                category: .assigned,
                presetBoosts: [.inboxTriage: 10]
            )
        case .prAuthoredOpen:
            RankingSignalDefinition(
                id: self,
                title: "Authored open PR",
                detail: "Your open non-draft PR waiting on review with no active blockers",
                weight: .fixed(25),
                group: .pullRequests,
                category: .prShip,
                severity: .info,
                presetBoosts: [.shipMyPRs: 10]
            )
        case .prReviewRequestedDirect:
            RankingSignalDefinition(
                id: self,
                title: "Direct review requested",
                detail: "You were directly requested to review an open PR",
                weight: .fixed(75),
                group: .reviewsAndMentions,
                category: .review,
                severity: .high,
                presetBoosts: [.unblockTeam: 15],
                toggle: .mentionsAndReviews
            )
        case .mentionDirect:
            RankingSignalDefinition(
                id: self,
                title: "Direct @mention",
                detail: "Someone mentioned you and is waiting on your reply",
                weight: .fixed(65),
                group: .reviewsAndMentions,
                category: .mention,
                severity: .high,
                presetBoosts: [.unblockTeam: 10],
                toggle: .mentionsAndReviews
            )
        case .prReviewRequestedTeam:
            RankingSignalDefinition(
                id: self,
                title: "Team review requested",
                detail: "Review requested via a team you belong to",
                weight: .fixed(45),
                group: .reviewsAndMentions,
                category: .review,
                presetBoosts: [.unblockTeam: 15],
                toggle: .mentionsAndReviews
            )
        case .issueAssigned:
            RankingSignalDefinition(
                id: self,
                title: "Assigned issue",
                detail: "Open issue assigned to you",
                weight: .fixed(50),
                group: .issuesAndRepos,
                category: .assigned,
                presetBoosts: [.inboxTriage: 10]
            )
        case .repoOpenPR:
            RankingSignalDefinition(
                id: self,
                title: "Open PR in owned repo",
                detail: "Open PR in one of your Personal repositories",
                weight: .fixed(40),
                group: .issuesAndRepos,
                category: .repository
            )
        case .repoOpenIssue:
            RankingSignalDefinition(
                id: self,
                title: "Open issue in owned repo",
                detail: "Unassigned open issue in one of your Personal repositories",
                weight: .fixed(30),
                group: .issuesAndRepos,
                category: .repository
            )
        case .notifUnreadAuthorOrComment:
            RankingSignalDefinition(
                id: self,
                title: "Unread activity notification",
                detail: "Unread comment, author, assign, mention, review, or CI update",
                weight: .fixed(35),
                group: .notifications,
                category: .notification,
                presetBoosts: [.inboxTriage: 15]
            )
        case .notifUnreadSubscribed:
            RankingSignalDefinition(
                id: self,
                title: "Subscribed notification",
                detail: "Unread passive thread or state-change update",
                weight: .fixed(15),
                group: .notifications,
                category: .notification,
                severity: .info,
                presetBoosts: [.inboxTriage: 15]
            )
        case .modSecurityOrBounty:
            RankingSignalDefinition(
                id: self,
                title: "Security or bounty",
                detail: "Task has a security or bounty label or project column",
                weight: .fixed(25),
                group: .boosts,
                category: .modifier,
                severity: .high
            )
        case .modSnoozeWoke:
            RankingSignalDefinition(
                id: self,
                title: "Snooze expired",
                detail: "Task recently woke from a local snooze",
                weight: .fixed(15),
                group: .boosts,
                category: .modifier
            )
        case .modEpicSubIssue:
            RankingSignalDefinition(
                id: self,
                title: "Epic sub-issue",
                detail: "Sub-issue under an open epic assigned to you",
                weight: .fixed(10),
                group: .boosts,
                category: .modifier
            )
        case .modSmallPRQuickWin:
            RankingSignalDefinition(
                id: self,
                title: "Small PR quick win",
                detail: "Review request with 150 or fewer changed lines",
                weight: .fixed(8),
                group: .boosts,
                category: .modifier
            )
        case .modMultiSource:
            RankingSignalDefinition(
                id: self,
                title: "Multiple sources",
                detail: "Task appears across two or more independent channels",
                weight: .range(
                    min: RankingTuning.default.multiSourcePointsPerExtraChannel,
                    max: RankingTuning.default.multiSourceCap
                ),
                group: .boosts,
                category: .modifier
            )
        case .modReviewCIFailing:
            RankingSignalDefinition(
                id: self,
                title: "Review PR has failing CI",
                detail: "Someone else's review request whose checks are failing",
                weight: .fixed(-15),
                group: .dampeners,
                category: .modifier
            )
        case .modBotAuthor:
            RankingSignalDefinition(
                id: self,
                title: "Bot-authored task",
                detail: "Automated bot PR or issue (excluding Copilot tasks)",
                weight: .fixed(-20),
                group: .dampeners,
                category: .modifier
            )
        case .modSelfLastActor:
            RankingSignalDefinition(
                id: self,
                title: "Waiting on reply",
                detail: "You were the last person to act with no active blocker",
                weight: .fixed(-25),
                group: .dampeners,
                category: .modifier
            )
        case .modParked:
            RankingSignalDefinition(
                id: self,
                title: "Parked (Backlog / Icebox)",
                detail: "Task is in a Backlog, Icebox, Later, or On Hold column/label",
                weight: .fixed(-30),
                group: .dampeners,
                category: .modifier,
                severity: .info
            )
        case .modBlocked:
            RankingSignalDefinition(
                id: self,
                title: "Blocked task",
                detail: "Blocked by open issues or a Blocked column/label",
                weight: .fixed(-30),
                group: .dampeners,
                category: .modifier,
                severity: .info
            )
        case .modDraftPR:
            RankingSignalDefinition(
                id: self,
                title: "Draft PR",
                detail: "WIP draft PR without passing CI or workflow approvals",
                weight: .fixed(-35),
                group: .dampeners,
                category: .modifier
            )
        case .timeAdjustment:
            RankingSignalDefinition(
                id: self,
                title: "Recency & aging",
                detail: "Freshness boost, overdue review aging, and stale backlog decay",
                weight: .range(
                    min: RankingTuning.default.timeAdjustmentRange.lowerBound,
                    max: RankingTuning.default.timeAdjustmentRange.upperBound
                ),
                group: .time,
                category: .time
            )
        case .secondaryCapAdjustment, .fallbackOpen, .aiRefinementOnDevice, .aiRefinementRemote:
            nil
        }
    }
}
