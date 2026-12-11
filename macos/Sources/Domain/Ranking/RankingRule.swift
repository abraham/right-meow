import Foundation

/// One self-contained ranking rule: decides whether its signal or modifier applies to a task, and what its
/// badge and explanation say.
///
/// Weight, severity, category, preset boosts, and toggles come from the rule's `RankingSignalDefinition`, so adding
/// a signal means adding a `RankingSignalID` case with a definition and one rule in `RankingRule+Signals.swift` or
/// `RankingRule+Modifiers.swift`.
struct RankingRule: Sendable {
    typealias Facts = RuleBasedPrioritizer.TaskFacts

    /// Inputs shared by every task in one ranking pass.
    struct Environment {
        let context: RankingContext
        let tuning: RankingTuning
    }

    let id: RankingSignalID
    /// Rules that switch this one off when they match. Each must come earlier in `RankingRule.all`.
    let suppressedBy: Set<RankingSignalID>
    let match: @Sendable (_ facts: Facts, _ environment: Environment) -> RuleMatch?

    init(
        _ id: RankingSignalID,
        suppressedBy: Set<RankingSignalID> = [],
        match: @escaping @Sendable (_ facts: Facts, _ environment: Environment) -> RuleMatch?
    ) {
        self.id = id
        self.suppressedBy = suppressedBy
        self.match = match
    }

    /// Signal rules, then modifier rules, in evaluation order.
    static let all: [RankingRule] = signals + modifiers

    /// IDs of every signal whose definition has `category`, e.g. all PR blockers.
    static func signalIDs(in category: SignalCategory) -> Set<RankingSignalID> {
        Set(RankingSignalID.allCases.filter { $0.definition?.category == category })
    }
}

struct RuleMatch {
    /// Reason badge. Signals always show one; modifiers only when the context is worth a badge.
    let badgeText: String?
    /// Score component explanation.
    let explanation: String
    /// Replaces the definition's base weight for modifiers whose size varies; the user's multiplier still applies.
    let delta: Double?

    /// A signal match whose badge doubles as its explanation.
    static func badge(_ text: String) -> Self {
        Self(badgeText: text, explanation: text, delta: nil)
    }

    static func modifier(_ explanation: String, badge: String? = nil, delta: Double? = nil) -> Self {
        Self(badgeText: badge, explanation: explanation, delta: delta)
    }
}
