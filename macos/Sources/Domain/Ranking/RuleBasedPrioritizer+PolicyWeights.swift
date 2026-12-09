import Foundation

// MARK: - Declarative Policy Weight Resolution (Presets, Toggles & Per-Signal Multipliers)

extension RuleBasedPrioritizer {
    /// Resolves the effective weight of a matched primary/secondary signal by composing
    /// its canonical base weight, preset boost, boolean toggle scale, and user multiplier.
    static func resolvedSignalWeight(for signalID: RankingSignalID, policy: RankingPolicy) -> Double {
        let base = signalID.baseWeight
        let boosted = base + presetBoost(for: signalID, preset: policy.preset)
        let toggled = boosted * toggleScale(for: signalID, policy: policy)
        return toggled * policy.multiplier(for: signalID)
    }

    private static func presetBoost(for signalID: RankingSignalID, preset: RankingPreset) -> Double {
        switch signalID {
        case .copilotWaitingForUser, .copilotCompletedReview, .copilotFailed:
            preset == .shipMyPRs ? 10 : 0
        case .prWorkflowsAwaitingApproval:
            (preset == .unblockTeam || preset == .shipMyPRs) ? 10 : 0
        case .prAuthoredMergeConflict, .prAuthoredCIFailing, .prAuthoredChangesRequested,
            .prAuthoredUnresolvedThreads, .prAuthoredReadyToMerge, .prDraftReadyForReview:
            preset == .shipMyPRs ? 15 : 0
        case .prAuthoredOpen:
            preset == .shipMyPRs ? 10 : 0
        case .prReviewRequestedDirect, .prReviewRequestedTeam:
            preset == .unblockTeam ? 15 : 0
        case .mentionDirect:
            preset == .unblockTeam ? 10 : 0
        case .issueAssigned, .prAssignedOpen:
            preset == .inboxTriage ? 10 : 0
        case .notifUnreadAuthorOrComment, .notifUnreadSubscribed:
            preset == .inboxTriage ? 15 : 0
        default:
            0
        }
    }

    private static func toggleScale(for signalID: RankingSignalID, policy: RankingPolicy) -> Double {
        switch signalID {
        case .copilotWaitingForUser, .copilotCompletedReview, .copilotFailed:
            policy.prioritizeCopilotSessions ? 1.0 : 0.45
        case .prWorkflowsAwaitingApproval, .prAuthoredMergeConflict, .prAuthoredCIFailing,
            .prAuthoredChangesRequested, .prAuthoredUnresolvedThreads:
            policy.prioritizePRBlockers ? 1.0 : 0.50
        case .prReviewRequestedDirect, .prReviewRequestedTeam, .mentionDirect:
            policy.boostMentionsAndReviews ? 1.0 : 0.70
        default:
            1.0
        }
    }
}
