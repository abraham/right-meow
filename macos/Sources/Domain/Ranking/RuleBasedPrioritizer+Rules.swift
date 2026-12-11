import Foundation

// MARK: - Stage 4: Rule Evaluation (signals, then modifiers)

extension RuleBasedPrioritizer {
    struct SignalMatch {
        let signalID: RankingSignalID
        let weight: Double
        let badgeText: String
        let severity: ReasonSeverity
        let category: SignalCategory
    }

    struct ModifierMatch {
        let component: ScoreComponent
        let reason: RankingReason?
        let isDampener: Bool
    }

    struct RuleMatches {
        /// Ordered by resolved weight (then ID), so the first one is the primary signal.
        let signals: [SignalMatch]
        /// In `RankingRule.modifiers` order.
        let modifiers: [ModifierMatch]
    }

    /// Runs every rule in `RankingRule.all` order, skipping rules whose declared suppressors already matched.
    func matchRules(_ facts: TaskFacts, context: RankingContext, policy: RankingPolicy) -> RuleMatches {
        var matchedIDs: Set<RankingSignalID> = []
        func evaluate(_ rule: RankingRule) -> (RuleMatch, RankingSignalDefinition)? {
            guard rule.suppressedBy.isDisjoint(with: matchedIDs), let match = rule.match(facts, context) else {
                return nil
            }
            guard let definition = rule.id.definition else {
                assertionFailure("Rule \(rule.id.rawValue) has no definition")
                return nil
            }
            matchedIDs.insert(rule.id)
            return (match, definition)
        }

        var signals: [SignalMatch] = RankingRule.signals.compactMap { rule in
            guard let (match, definition) = evaluate(rule) else { return nil }
            return SignalMatch(
                signalID: rule.id,
                weight: Self.resolvedSignalWeight(for: rule.id, policy: policy),
                badgeText: match.badgeText ?? match.explanation,
                severity: definition.severity,
                category: definition.category
            )
        }
        signals.sort { lhs, rhs in
            let lWeight = RankedTaskComparator.scoreKey(lhs.weight)
            let rWeight = RankedTaskComparator.scoreKey(rhs.weight)
            if lWeight != rWeight {
                return lWeight > rWeight
            }
            return lhs.signalID < rhs.signalID
        }

        let modifiers: [ModifierMatch] = RankingRule.modifiers.compactMap { rule in
            guard let (match, definition) = evaluate(rule) else { return nil }
            let delta = (match.delta ?? definition.id.baseWeight) * policy.multiplier(for: rule.id)
            return ModifierMatch(
                component: ScoreComponent(
                    signalID: rule.id,
                    delta: delta,
                    explanation: match.explanation,
                    category: definition.category
                ),
                reason: match.badgeText.map {
                    RankingReason(badgeText: $0, severity: definition.severity, signalID: rule.id)
                },
                isDampener: delta < 0
            )
        }

        return RuleMatches(signals: signals, modifiers: modifiers)
    }
}
