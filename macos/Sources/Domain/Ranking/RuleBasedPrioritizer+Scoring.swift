import Foundation

// MARK: - Stage 5: Score Composition (max-primary + bounded-additive) & Reason Selection

extension RuleBasedPrioritizer {
    func evaluate(_ facts: TaskFacts, context: RankingContext, policy: RankingPolicy) -> RankedTask {
        let matches = matchRules(facts, context: context, policy: policy)
        let signals = matches.signals

        // Max-primary + bounded-additive secondary accumulation
        let primarySignal = signals.first
        let primaryScore = primarySignal?.weight ?? 0
        var components: [ScoreComponent] = signals.enumerated().map { index, signal in
            ScoreComponent(
                signalID: signal.signalID,
                delta: index == 0 ? signal.weight : signal.weight * tuning.secondaryScale,
                explanation: signal.badgeText,
                category: signal.category,
                badgeText: signal.badgeText
            )
        }
        let rawSecondary = components.dropFirst().reduce(0) { $0 + $1.delta }
        let boundedSecondary = min(rawSecondary, tuning.secondaryCap)
        if rawSecondary - boundedSecondary > 0.001 {
            // Preserve the explainability invariant: sum(components.delta) == deterministicScore.
            components.append(
                ScoreComponent(
                    signalID: .secondaryCapAdjustment,
                    delta: boundedSecondary - rawSecondary,
                    explanation: "Secondary signal cap (+\(Int(tuning.secondaryCap)))",
                    category: .modifier
                )
            )
        }

        let modifiers = matches.modifiers
        let modifiersSum = modifiers.reduce(0) { $0 + $1.delta }
        components.append(contentsOf: modifiers)

        let timeComponent = evaluateTimeDynamics(
            facts: facts,
            context: context,
            primarySignalID: primarySignal?.signalID,
            policy: policy
        )
        if abs(timeComponent.delta) > 0.001 {
            components.append(timeComponent)
        }

        let totalScore = primaryScore + boundedSecondary + modifiersSum + timeComponent.delta
        let reasons = Self.selectReasons(from: components)

        return RankedTask(
            item: facts.item,
            primarySignalID: primarySignal?.signalID,
            deterministicScore: totalScore,
            finalScore: totalScore,
            components: components,
            reasons: reasons
        )
    }

    /// Top three badged components by impact. Positive reasons always come before dampener context badges so a
    /// dampener never takes slot #1.
    private static func selectReasons(from components: [ScoreComponent]) -> [RankingReason] {
        let badged = components.filter { $0.badgeText != nil }.sorted { lhs, rhs in
            let lhsIsDampener = lhs.delta < 0
            let rhsIsDampener = rhs.delta < 0
            if lhsIsDampener != rhsIsDampener {
                return !lhsIsDampener
            }
            let lImpact = RankedTaskComparator.scoreKey(abs(lhs.delta))
            let rImpact = RankedTaskComparator.scoreKey(abs(rhs.delta))
            if lImpact != rImpact {
                return lImpact > rImpact
            }
            return lhs.signalID < rhs.signalID
        }
        let reasons = badged.prefix(3).compactMap { component in
            component.badgeText.map {
                RankingReason(
                    badgeText: $0,
                    severity: component.signalID.definition?.severity ?? .normal,
                    signalID: component.signalID
                )
            }
        }
        if reasons.isEmpty {
            return [RankingReason(badgeText: "Needs attention", severity: .info, signalID: .fallbackOpen)]
        }
        return reasons
    }
}
