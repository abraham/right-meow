import Foundation

/// Pure, deterministic, explainable max-primary + bounded-additive prioritization engine
/// implementing `docs/prioritization-engine.md`.
///
/// Policy weight resolution, per-channel signal extractors, and modifiers/time dynamics live in
/// same-folder `RuleBasedPrioritizer+*.swift` extensions; deterministic tie-breaking is shared via
/// `RankedTaskComparator`.
package struct RuleBasedPrioritizer: TaskPrioritizing {
    private static let secondaryScale: Double = 0.35
    private static let secondaryCap: Double = 35.0
    /// Kanban labels and project columns that mean "not now", in `normalizedWorkflowTerm` form.
    static let parkedTerms: Set<String> = ["backlog", "icebox", "someday", "later", "onhold"]
    static let blockedTerms: Set<String> = ["blocked"]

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
        let eligible = deduplicated.filter { isEligible($0, context: context, policy: policy) }

        return
            eligible
            .map { evaluate($0, context: context, policy: policy, epicHierarchy: epicHierarchy) }
            .sorted(by: RankedTaskComparator.areInIncreasingOrder)
    }

    struct EpicHierarchyIndex {
        let assignedEpicKeys: Set<String>
        let ancestorsByIssueKey: [String: [String]]

        func isSubIssueOfAssignedEpic(_ item: TaskItem) -> Bool {
            guard item.kind == .issue, item.isOpen, !assignedEpicKeys.isEmpty else { return false }
            let selfKey = item.canonicalID.rawValue.lowercased()
            var visited: Set<String> = [selfKey]
            var queue: [String] = ancestorsByIssueKey[selfKey] ?? []
            var index = 0
            while index < queue.count {
                let ancestorKey = queue[index]
                index += 1
                guard visited.insert(ancestorKey).inserted else { continue }
                if assignedEpicKeys.contains(ancestorKey) {
                    return true
                }
                if let higherAncestors = ancestorsByIssueKey[ancestorKey] {
                    queue.append(contentsOf: higherAncestors)
                }
            }
            return false
        }
    }

    /// Indexes open assigned epics and issue ancestor chains within the active workspace scope
    /// prior to snooze/skip filtering so snoozing or skipping an epic still boosts its sub-issues.
    private func buildEpicHierarchy(from items: [TaskItem], scope: WorkspaceScope) -> EpicHierarchyIndex {
        var assignedEpicKeys: Set<String> = []
        var ancestorsByIssueKey: [String: [String]] = [:]

        for item in items where item.kind == .issue && scope.matches(repoOwner: item.repoOwner) {
            let key = item.canonicalID.rawValue.lowercased()
            if item.isOpen, item.sources.contains(.assignedIssue), item.issueMetadata?.isEpic == true {
                assignedEpicKeys.insert(key)
            }
            if let ancestors = item.issueMetadata?.ancestorIssueIDs, !ancestors.isEmpty {
                ancestorsByIssueKey[key] = ancestors.map { $0.rawValue.lowercased() }
            }
        }
        return EpicHierarchyIndex(assignedEpicKeys: assignedEpicKeys, ancestorsByIssueKey: ancestorsByIssueKey)
    }

    // MARK: - Stage 3: Eligibility Gate

    private func isEligible(_ item: TaskItem, context: RankingContext, policy: RankingPolicy) -> Bool {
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
            item.prHealth?.isDraft == true,
            !item.sources.contains(.directMention),
            !hasActivePRBlocker(item)
        {
            return false
        }

        return true
    }

    // MARK: - Stage 4 & 5: Scoring Composition & Reason Selection

    private func evaluate(
        _ item: TaskItem,
        context: RankingContext,
        policy: RankingPolicy,
        epicHierarchy: EpicHierarchyIndex
    ) -> RankedTask {
        let (signals, facts) = extractSignals(
            for: item,
            context: context,
            policy: policy,
            epicHierarchy: epicHierarchy
        )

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

        let modifiers = evaluateModifiers(facts: facts, context: context, policy: policy)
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
            item: item,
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

    // MARK: - Helpers

    func isAuthoredOrAssignedPR(_ item: TaskItem, currentUserLogin: String) -> Bool {
        item.sources.contains(.authoredPR)
            || item.sources.contains(.assignedPR)
            || item.authorLogin.caseInsensitiveCompare(currentUserLogin) == .orderedSame
    }

    private func hasActivePRBlocker(_ item: TaskItem) -> Bool {
        guard let health = item.prHealth else { return false }
        if health.workflowsAwaitingApprovalCount > 0 { return true }
        if health.mergeableState == .known(.conflicting) { return true }
        if case .known(.failing) = health.checksState { return true }
        if health.reviewDecision == .known(.changesRequested) { return true }
        if health.hasUnresolvedReviewThreads == .known(true) { return true }
        return false
    }
}
