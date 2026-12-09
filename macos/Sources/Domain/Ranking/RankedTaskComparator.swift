import Foundation

/// Single deterministic 5-level tie-breaking comparator shared by `RuleBasedPrioritizer`
/// and `TaskAIRefinementGuardrails.apply(...)`.
package enum RankedTaskComparator {
    package static func areInIncreasingOrder(_ lhs: RankedTask, _ rhs: RankedTask) -> Bool {
        if abs(lhs.finalScore - rhs.finalScore) > 0.001 {
            return lhs.finalScore > rhs.finalScore
        }
        if abs(lhs.primarySignalScore - rhs.primarySignalScore) > 0.001 {
            return lhs.primarySignalScore > rhs.primarySignalScore
        }
        if abs(lhs.deterministicScore - rhs.deterministicScore) > 0.001 {
            return lhs.deterministicScore > rhs.deterministicScore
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
