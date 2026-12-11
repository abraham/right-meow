import Foundation

/// Single deterministic tie-breaking comparator shared by `RuleBasedPrioritizer`
/// and `TaskAIRefinementGuardrails.apply(...)`.
package enum RankedTaskComparator {
    /// Rounds a score to the nearest 0.001 so near-equal scores compare as ties. Comparing these keys exactly
    /// keeps ties transitive, unlike `abs(lhs - rhs) > 0.001`, which can order three tasks in a cycle.
    static func scoreKey(_ score: Double) -> Double {
        (score * 1_000).rounded()
    }

    package static func areInIncreasingOrder(_ lhs: RankedTask, _ rhs: RankedTask) -> Bool {
        let lFinal = scoreKey(lhs.finalScore)
        let rFinal = scoreKey(rhs.finalScore)
        if lFinal != rFinal {
            return lFinal > rFinal
        }
        let lPrimary = scoreKey(lhs.primarySignalScore)
        let rPrimary = scoreKey(rhs.primarySignalScore)
        if lPrimary != rPrimary {
            return lPrimary > rPrimary
        }
        let lDeterministic = scoreKey(lhs.deterministicScore)
        let rDeterministic = scoreKey(rhs.deterministicScore)
        if lDeterministic != rDeterministic {
            return lDeterministic > rDeterministic
        }
        if lhs.item.isAuthorBot != rhs.item.isAuthorBot {
            return !lhs.item.isAuthorBot
        }
        let lDate = lhs.item.lastHumanActivityAt ?? lhs.item.updatedAt
        let rDate = rhs.item.lastHumanActivityAt ?? rhs.item.updatedAt
        if lDate != rDate {
            return lDate > rDate
        }
        if let lDiff = diffSize(for: lhs.item),
            let rDiff = diffSize(for: rhs.item),
            lDiff != rDiff
        {
            return lDiff < rDiff
        }
        return lhs.item.canonicalID < rhs.item.canonicalID
    }

    private static func diffSize(for item: TaskItem) -> Int? {
        guard let add = item.prHealth?.additions, let del = item.prHealth?.deletions else { return nil }
        return add + del
    }
}
