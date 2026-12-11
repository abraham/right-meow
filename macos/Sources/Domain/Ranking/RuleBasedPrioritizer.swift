import Foundation

/// Pure, deterministic, explainable max-primary + bounded-additive prioritization engine
/// implementing `docs/prioritization-engine.md`.
///
/// `rank` runs the pipeline; each stage lives in a same-folder extension:
/// - `+Facts`: per-task facts, the epic index, and label/project-column markers (Stage 4)
/// - `+Eligibility`: scope, snooze/skip, and actionability filtering (Stage 3)
/// - `+Rules`: runs the declarative `RankingRule` registry (`RankingRule+Signals.swift`, `RankingRule+Modifiers.swift`)
/// - `+TimeDynamics`: recency boost and anti-starvation aging
/// - `+Scoring`: score composition and reason selection (Stage 5)
///
/// Signal metadata and weights live in `RankingSignalID+Definitions.swift`, numeric knobs in `RankingTuning`, and
/// deterministic tie-breaking in `RankedTaskComparator`.
package struct RuleBasedPrioritizer: TaskPrioritizing {
    private let deduplicator: TaskDeduplicator
    let tuning: RankingTuning

    package init(deduplicator: TaskDeduplicator = TaskDeduplicator(), tuning: RankingTuning = .default) {
        self.deduplicator = deduplicator
        self.tuning = tuning
    }

    package func rank(
        items: [TaskItem],
        context: RankingContext,
        policy: RankingPolicy
    ) -> [RankedTask] {
        assertNotMainThread()

        // Storage already deduplicates on write; this pass keeps `rank` correct for callers passing raw source items.
        let deduplicated = deduplicator.deduplicate(items)
        let epicHierarchy = buildEpicHierarchy(from: deduplicated, scope: context.scope)

        return
            deduplicated
            .map { makeFacts(for: $0, context: context, epicHierarchy: epicHierarchy) }
            .filter { isEligible($0, context: context, policy: policy) }
            .map { evaluate($0, context: context, policy: policy) }
            .sorted(by: RankedTaskComparator.areInIncreasingOrder)
    }
}
