import Foundation

/// Ordered urgency tiers used by Stage 7 focus stability (`FocusStabilizer`) so higher-tier
/// interrupts (e.g., Copilot waiting for user input or a critical PR blocker) preempt passive
/// background-refresh hysteresis cleanly.
package enum FocusUrgencyTier: Int, Comparable, Equatable, Sendable {
    case standard = 0
    case high = 1
    case criticalPR = 2
    case copilotWaiting = 3

    package static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Copilot waiting for the user outranks everything; otherwise the highest definition severity decides.
    package init(signalIDs: some Sequence<RankingSignalID>) {
        var tier = Self.standard
        for signalID in signalIDs {
            if signalID == .copilotWaitingForUser {
                self = .copilotWaiting
                return
            }
            switch signalID.definition?.severity {
            case .critical: tier = max(tier, .criticalPR)
            case .high: tier = max(tier, .high)
            case .normal, .info, nil: break
            }
        }
        self = tier
    }
}

/// Pure Stage 7 anti-thrash focus stabilizer: enforces hard pinning during active user input
/// and `+12 pt` passive-refresh hysteresis unless a contender enters a higher critical urgency tier.
package enum FocusStabilizer {
    package static let passiveSwitchHysteresisPoints: Double = 12.0

    package static func stabilize(
        ranked: [RankedTask],
        previousTopID: TaskCanonicalID?,
        isPinned: Bool,
        applyPassiveHysteresis: Bool,
        hysteresisPoints: Double = passiveSwitchHysteresisPoints
    ) -> [RankedTask] {
        guard ranked.count > 1,
            let previousTopID,
            let currentIndex = ranked.firstIndex(where: { $0.id == previousTopID }),
            currentIndex != 0
        else {
            return ranked
        }

        // 1. Hard pin whenever an inline composer / confirmation / in-flight action is active.
        if isPinned {
            return moveToFront(at: currentIndex, in: ranked)
        }

        // 2. Passive background refresh hysteresis (+12 pt threshold unless contender enters a higher critical tier).
        if applyPassiveHysteresis {
            let contender = ranked[0]
            let existing = ranked[currentIndex]
            let contenderTier = contender.urgency
            let existingTier = existing.urgency
            let entersHigherCriticalTier = contenderTier >= .criticalPR && contenderTier > existingTier
            if !entersHigherCriticalTier
                && (contender.finalScore - existing.finalScore) < hysteresisPoints
            {
                return moveToFront(at: currentIndex, in: ranked)
            }
        }

        return ranked
    }

    private static func moveToFront(at index: Int, in list: [RankedTask]) -> [RankedTask] {
        var reordered = list
        let pinned = reordered.remove(at: index)
        reordered.insert(pinned, at: 0)
        return reordered
    }
}
