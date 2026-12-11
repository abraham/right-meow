import Foundation

// MARK: - Declarative Policy Weight Resolution (Presets, Toggles & Per-Signal Multipliers)

extension RuleBasedPrioritizer {
    /// Resolves the effective weight of a matched primary/secondary signal by composing its canonical base weight,
    /// its definition's preset boost and toggle scale, and the user's per-signal multiplier.
    static func resolvedSignalWeight(for signalID: RankingSignalID, policy: RankingPolicy) -> Double {
        let definition = signalID.definition
        let boosted = signalID.baseWeight + (definition?.presetBoosts[policy.preset] ?? 0)
        let toggleScale =
            definition?.toggle.map { $0.isEnabled(in: policy) ? 1.0 : $0.disabledScale } ?? 1.0
        return boosted * toggleScale * policy.multiplier(for: signalID)
    }
}
