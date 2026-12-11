import Foundation

/// Pure, deterministic, explainable max-primary + bounded-additive prioritization engine
/// implementing `docs/prioritization-engine.md`.
///
/// Each signal and modifier is a declarative `RankingRule` (`RankingRule+Signals.swift`, `RankingRule+Modifiers.swift`).
/// Per-task facts, rule evaluation, policy weight resolution, and time dynamics live in same-folder
/// `RuleBasedPrioritizer+*.swift` extensions; deterministic tie-breaking is shared via `RankedTaskComparator`.
package struct RuleBasedPrioritizer: TaskPrioritizing {
    private static let secondaryScale: Double = 0.35
    private static let secondaryCap: Double = 35.0

    private let deduplicator: TaskDeduplicator

    package init(deduplicator: TaskDeduplicator = TaskDeduplicator()) {
        self.deduplicator = deduplicator
    }

    package func rank(
        items: [TaskItem],
        context: RankingContext,
        policy: RankingPolicy
    ) -> [RankedTask] {
        assertNotMainThread()

        let deduplicated = deduplicator.deduplicate(items)
        let epicHierarchy = buildEpicHierarchy(from: deduplicated, scope: context.scope)

        return
            deduplicated
            .map { makeFacts(for: $0, context: context, epicHierarchy: epicHierarchy) }
            .filter { isEligible($0, context: context, policy: policy) }
            .map { evaluate($0, context: context, policy: policy) }
            .sorted(by: RankedTaskComparator.areInIncreasingOrder)
    }

    // MARK: - Stage 3: Eligibility Gate

    private func isEligible(_ facts: TaskFacts, context: RankingContext, policy: RankingPolicy) -> Bool {
        let item = facts.item
        guard context.scope.matches(repoOwner: item.repoOwner) else { return false }
        guard !context.snoozedIDs.contains(item.canonicalID) else { return false }
        guard !context.skippedIDs.contains(item.canonicalID) else { return false }

        // Drop closed/merged items unless an unread notification explicitly requires attention.
        if !item.isOpen && item.notificationThreadID == nil {
            return false
        }

        // Drop non-actionable standalone Copilot sessions (queued, in_progress, cancelled).
        if item.kind == .copilotSession,
            let state = item.copilotState,
            state == .queued || state == .inProgress || state == .cancelled
        {
            return false
        }

        // If draft PRs are excluded by policy, drop quiet drafts with no direct mention or active blocker.
        if !policy.includeDraftPRs,
            facts.isDraft,
            !item.sources.contains(.directMention),
            !facts.prHealthShowsBlocker
        {
            return false
        }

        return true
    }

    // MARK: - Stage 4 & 5: Scoring Composition & Reason Selection

    private func evaluate(_ facts: TaskFacts, context: RankingContext, policy: RankingPolicy) -> RankedTask {
        let matches = matchRules(facts, context: context, policy: policy)
        let signals = matches.signals

        // Max-primary + bounded-additive secondary accumulation
        let primarySignal = signals.first
        let primaryScore = primarySignal?.weight ?? 0
        var components: [ScoreComponent] = signals.enumerated().map { index, signal in
            ScoreComponent(
                signalID: signal.signalID,
                delta: index == 0 ? signal.weight : signal.weight * Self.secondaryScale,
                explanation: signal.badgeText,
                category: signal.category,
                badgeText: signal.badgeText
            )
        }
        let rawSecondary = components.dropFirst().reduce(0) { $0 + $1.delta }
        let boundedSecondary = min(rawSecondary, Self.secondaryCap)
        if rawSecondary - boundedSecondary > 0.001 {
            // Preserve the explainability invariant: sum(components.delta) == deterministicScore.
            components.append(
                ScoreComponent(
                    signalID: .secondaryCapAdjustment,
                    delta: boundedSecondary - rawSecondary,
                    explanation: "Secondary signal cap (+\(Int(Self.secondaryCap)))",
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
