package import Foundation

/// Every numeric knob of the ranking engine in one place, so tuning is a data change and tests can vary it.
///
/// Signal and modifier base weights live on `RankingSignalDefinition`; these are the thresholds, caps, and windows
/// around them. Production uses `.default`.
package struct RankingTuning: Equatable, Sendable {
    package struct FreshnessBoost: Equatable, Sendable {
        /// Applies when the task's last activity is at most this old.
        package let maxAge: TimeInterval
        package let points: Double

        package init(maxAge: TimeInterval, points: Double) {
            self.maxAge = maxAge
            self.points = points
        }
    }

    package struct AIRefinementLimits: Equatable, Sendable {
        /// Top-K candidates sent to the model.
        package let maxCandidates: Int
        /// Largest score change the model may apply to one task, in either direction.
        package let maxDelta: Double

        package init(maxCandidates: Int, maxDelta: Double) {
            self.maxCandidates = maxCandidates
            self.maxDelta = maxDelta
        }
    }

    // MARK: Score composition

    /// Scale applied to every matched signal after the primary one.
    package var secondaryScale: Double = 0.35
    /// Most points all secondary signals together can add.
    package var secondaryCap: Double = 35

    // MARK: Modifiers

    /// `mod.multi_source` points per independent actionable channel beyond the first.
    package var multiSourcePointsPerExtraChannel: Double = 6
    package var multiSourceCap: Double = 12
    /// How long after a snooze expires the task gets the `mod.snooze_woke` bump.
    package var snoozeWakeWindow: TimeInterval = 7_200
    /// Largest diff (additions + deletions) a review request can have and still get `mod.small_pr_quick_win`.
    package var smallPRMaxChangedLines: Int = 150

    // MARK: Time dynamics

    /// Checked in order; the first step whose `maxAge` covers the task's age applies.
    package var freshnessBoosts: [FreshnessBoost] = [
        FreshnessBoost(maxAge: 3_600, points: 15),
        FreshnessBoost(maxAge: 21_600, points: 10),
        FreshnessBoost(maxAge: 86_400, points: 5),
        FreshnessBoost(maxAge: 259_200, points: 2),
    ]
    /// Open non-draft review requests older than this gain `overdueReviewPointsPerDay`, up to `overdueReviewCap`.
    package var overdueReviewAfter: TimeInterval = 172_800
    package var overdueReviewPointsPerDay: Double = 3
    package var overdueReviewCap: Double = 12
    /// Assigned issues untouched this long lose `staleAssignedIssuePenalty`, unless directly mentioned.
    package var staleAssignedIssueAfter: TimeInterval = 1_209_600
    package var staleAssignedIssuePenalty: Double = 5
    /// Tasks whose primary signal is a subscribed notification lose points per day after this age, up to the cap.
    package var passiveNotificationDecayAfter: TimeInterval = 259_200
    package var passiveNotificationDecayPerDay: Double = 3
    package var passiveNotificationDecayCap: Double = 15
    /// Bounds on the combined time adjustment, before the user's multiplier.
    package var timeAdjustmentRange: ClosedRange<Double> = -15...18

    // MARK: Focus stability

    /// Points a contender must lead the focused task by to replace it during a passive background refresh.
    package var passiveSwitchHysteresis: Double = 12

    // MARK: AI refinement

    package var onDeviceAILimits = AIRefinementLimits(maxCandidates: 8, maxDelta: 15)
    package var remoteAILimits = AIRefinementLimits(maxCandidates: 20, maxDelta: 25)

    package static let `default` = Self()

    package init() {}

    package func aiLimits(for tier: AICapabilityTier) -> AIRefinementLimits {
        switch tier {
        case .onDeviceSimple: onDeviceAILimits
        case .remoteComplex: remoteAILimits
        }
    }
}
