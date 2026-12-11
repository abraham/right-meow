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
        var components: [ScoreComponent] = []
        if let primary = primarySignal {
            components.append(
                ScoreComponent(
                    signalID: primary.signalID,
                    delta: primary.weight,
                    explanation: primary.badgeText,
                    category: primary.category
                )
            )
        }

        var rawSecondary: Double = 0
        for secondary in signals.dropFirst() {
            let scaled = secondary.weight * Self.secondaryScale
            rawSecondary += scaled
            components.append(
                ScoreComponent(
                    signalID: secondary.signalID,
                    delta: scaled,
                    explanation: secondary.badgeText,
                    category: secondary.category
                )
            )
        }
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
        let modifiersSum = modifiers.reduce(0) { $0 + $1.component.delta }
        components.append(contentsOf: modifiers.map(\.component))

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
        let reasons = selectReasons(signals: signals, modifiers: modifiers)

        return RankedTask(
            item: facts.item,
            primarySignalID: primarySignal?.signalID,
            deterministicScore: totalScore,
            finalScore: totalScore,
            components: components,
            reasons: reasons
        )
    }

    private func selectReasons(
        signals: [SignalMatch],
        modifiers: [ModifierMatch]
    ) -> [RankingReason] {
        struct ReasonCandidate {
            let reason: RankingReason
            let impact: Double
            let isDampener: Bool
        }

        var candidates: [ReasonCandidate] = signals.enumerated().map { idx, signal in
            let impact = idx == 0 ? signal.weight : signal.weight * Self.secondaryScale
            return ReasonCandidate(
                reason: RankingReason(
                    badgeText: signal.badgeText, severity: signal.severity, signalID: signal.signalID),
                impact: impact,
                isDampener: false
            )
        }
        for modifier in modifiers {
            guard let reason = modifier.reason else { continue }
            candidates.append(
                ReasonCandidate(
                    reason: reason,
                    impact: abs(modifier.component.delta),
                    isDampener: modifier.isDampener
                )
            )
        }

        // Actionable positive reasons always precede dampener context badges so dampeners don't steal slot #1.
        candidates.sort { lhs, rhs in
            if lhs.isDampener != rhs.isDampener {
                return !lhs.isDampener
            }
            let lImpact = RankedTaskComparator.scoreKey(lhs.impact)
            let rImpact = RankedTaskComparator.scoreKey(rhs.impact)
            if lImpact != rImpact {
                return lImpact > rImpact
            }
            return lhs.reason.signalID < rhs.reason.signalID
        }

        let topReasons = candidates.prefix(3).map(\.reason)
        if topReasons.isEmpty {
            return [RankingReason(badgeText: "Needs attention", severity: .info, signalID: .fallbackOpen)]
        }
        return topReasons
    }
}
