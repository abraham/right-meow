package enum RankingSignalID: String, CaseIterable, Codable, Equatable, Hashable, Comparable, Sendable {
    // Copilot
    case copilotWaitingForUser = "copilot.waiting_for_user"
    case copilotCompletedReview = "copilot.completed_review"
    case copilotFailed = "copilot.failed"

    // Pull Requests
    case prAuthoredMergeConflict = "pr.authored.merge_conflict"
    case prWorkflowsAwaitingApproval = "pr.workflows_awaiting_approval"
    case prAuthoredCIFailing = "pr.authored.ci_failing"
    case prAuthoredChangesRequested = "pr.authored.changes_requested"
    case prAuthoredUnresolvedThreads = "pr.authored.unresolved_threads"
    case prAuthoredReadyToMerge = "pr.authored.ready_to_merge"
    case prDraftReadyForReview = "pr.draft.ready_for_review"
    case prAssignedOpen = "pr.assigned.open"
    case prAuthoredOpen = "pr.authored.open"

    // Reviews & Mentions
    case prReviewRequestedDirect = "pr.review_requested.direct"
    case mentionDirect = "mention.direct"
    case prReviewRequestedTeam = "pr.review_requested.team"

    // Issues & Repositories
    case issueAssigned = "issue.assigned"
    case repoOpenPR = "repo.open_pr"
    case repoOpenIssue = "repo.open_issue"

    // Notifications
    case notifUnreadAuthorOrComment = "notif.unread.author_or_comment"
    case notifUnreadSubscribed = "notif.unread.subscribed"

    // Boosts
    case modSecurityOrBounty = "mod.security_or_bounty"
    case modSnoozeWoke = "mod.snooze_woke"
    case modEpicSubIssue = "mod.epic_sub_issue"
    case modSmallPRQuickWin = "mod.small_pr_quick_win"
    case modMultiSource = "mod.multi_source"

    // Dampeners
    case modReviewCIFailing = "mod.review_ci_failing"
    case modBotAuthor = "mod.bot_author"
    case modSelfLastActor = "mod.self_last_actor"
    case modParked = "mod.parked"
    case modBlocked = "mod.blocked"
    case modDraftPR = "mod.draft_pr"

    // Time Dynamics
    case timeAdjustment = "time.adjustment"

    // Non-configurable system / AI signals
    case secondaryCapAdjustment = "system.secondary_cap"
    case fallbackOpen = "fallback.open"
    case aiRefinementOnDevice = "ai.refinement.onDeviceSimple"
    case aiRefinementRemote = "ai.refinement.remoteComplex"

    package static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    package static func aiRefinement(for tier: AICapabilityTier) -> Self {
        switch tier {
        case .onDeviceSimple: .aiRefinementOnDevice
        case .remoteComplex: .aiRefinementRemote
        }
    }

    /// Canonical base weight or bounded range for every deterministic signal.
    package var baseWeight: Double {
        guard case .fixed(let value) = definition?.weight else { return 0 }
        return value
    }
}
