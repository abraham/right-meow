import Foundation

/// Pure, deterministic, explainable max-primary + bounded-additive prioritization engine
/// implementing `docs/prioritization-engine.md`.
package struct RuleBasedPrioritizer: TaskPrioritizing {
    private static let secondaryScale: Double = 0.35
    private static let secondaryCap: Double = 35.0
    /// Kanban labels and project columns that mean "not now", in `normalizedWorkflowTerm` form.
    private static let parkedTerms: Set<String> = ["backlog", "icebox", "someday", "later", "onhold"]
    private static let blockedTerms: Set<String> = ["blocked"]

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

        let evaluated = eligible.map { item in
            evaluate(item, context: context, policy: policy, epicHierarchy: epicHierarchy)
        }

        return evaluated.sorted { lhs, rhs in
            compare(lhs, rhs)
        }.map(\.rankedTask)
    }

    private struct EpicHierarchyIndex {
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

    // MARK: - Stage 4 & 5: Signal Extraction & Scoring

    private struct SignalMatch {
        let signalID: RankingSignalID
        let weight: Double
        let badgeText: String
        let severity: ReasonSeverity
        let category: SignalCategory
    }

    private struct EvaluatedTask {
        let rankedTask: RankedTask
        let primarySignalScore: Double
    }

    private func evaluate(
        _ item: TaskItem,
        context: RankingContext,
        policy: RankingPolicy,
        epicHierarchy: EpicHierarchyIndex
    ) -> EvaluatedTask {
        let isUserPR = isAuthoredOrAssignedPR(item, currentUserLogin: context.currentUserLogin)
        let isDraft = item.prHealth?.isDraft ?? false

        var signals: [SignalMatch] = []

        // 1. Copilot cloud agent signals
        if let copilotState = item.copilotState {
            let presetBoost: Double = (policy.preset == .shipMyPRs) ? 10 : 0
            let toggleScale: Double = policy.prioritizeCopilotSessions ? 1.0 : 0.45
            switch copilotState {
            case .waitingForUser:
                let signal: RankingSignalID = .copilotWaitingForUser
                signals.append(
                    SignalMatch(
                        signalID: signal,
                        weight: (signal.baseWeight + presetBoost) * toggleScale,
                        badgeText: "Copilot waiting for you",
                        severity: .critical,
                        category: .copilot
                    ))
            case .completed:
                let signal: RankingSignalID = .copilotCompletedReview
                signals.append(
                    SignalMatch(
                        signalID: signal,
                        weight: (signal.baseWeight + presetBoost) * toggleScale,
                        badgeText: "Copilot ready for review",
                        severity: .high,
                        category: .copilot
                    ))
            case .failed, .timedOut:
                let signal: RankingSignalID = .copilotFailed
                signals.append(
                    SignalMatch(
                        signalID: signal,
                        weight: (signal.baseWeight + presetBoost) * toggleScale,
                        badgeText: "Copilot task failed",
                        severity: .high,
                        category: .copilot
                    ))
            case .queued, .inProgress, .idle, .cancelled, .unknown:
                break
            }
        }

        // 2. Authored / Assigned PR health signals & workflow approval blockers
        var matchedPRBlocker = false
        var matchedWorkflowApproval = false
        var matchedReadyToMerge = false
        var matchedDraftReadyForReview = false
        if item.kind == .pullRequest && item.isOpen,
            let count = item.prHealth?.workflowsAwaitingApprovalCount,
            count > 0
        {
            matchedWorkflowApproval = true
            matchedPRBlocker = true
            let presetBoost: Double = (policy.preset == .unblockTeam || policy.preset == .shipMyPRs) ? 10 : 0
            let blockerScale: Double = policy.prioritizePRBlockers ? 1.0 : 0.50
            let label = count == 1 ? "1 workflow awaiting approval" : "\(count) workflows awaiting approval"
            let signal: RankingSignalID = .prWorkflowsAwaitingApproval
            signals.append(
                SignalMatch(
                    signalID: signal,
                    weight: (signal.baseWeight + presetBoost) * blockerScale,
                    badgeText: label,
                    severity: .critical,
                    category: .prBlocker
                ))
        }
        if item.kind == .pullRequest && item.isOpen && isUserPR, let health = item.prHealth {
            let shipBoost: Double = (policy.preset == .shipMyPRs) ? 15 : 0
            let blockerScale: Double = policy.prioritizePRBlockers ? 1.0 : 0.50

            if health.mergeableState == .known(.conflicting) {
                matchedPRBlocker = true
                let signal: RankingSignalID = .prAuthoredMergeConflict
                signals.append(
                    SignalMatch(
                        signalID: signal,
                        weight: (signal.baseWeight + shipBoost) * blockerScale,
                        badgeText: "Merge conflict",
                        severity: .critical,
                        category: .prBlocker
                    ))
            }
            if case .known(.failing(let count)) = health.checksState {
                matchedPRBlocker = true
                let label = count == 1 ? "1 check failing" : "\(count) checks failing"
                let signal: RankingSignalID = .prAuthoredCIFailing
                signals.append(
                    SignalMatch(
                        signalID: signal,
                        weight: (signal.baseWeight + shipBoost) * blockerScale,
                        badgeText: label,
                        severity: .critical,
                        category: .prBlocker
                    ))
            }
            if health.reviewDecision == .known(.changesRequested) {
                matchedPRBlocker = true
                let signal: RankingSignalID = .prAuthoredChangesRequested
                signals.append(
                    SignalMatch(
                        signalID: signal,
                        weight: (signal.baseWeight + shipBoost) * blockerScale,
                        badgeText: "Changes requested",
                        severity: .high,
                        category: .prBlocker
                    ))
            } else if health.hasUnresolvedReviewThreads == .known(true) {
                matchedPRBlocker = true
                let signal: RankingSignalID = .prAuthoredUnresolvedThreads
                signals.append(
                    SignalMatch(
                        signalID: signal,
                        weight: (signal.baseWeight + shipBoost) * blockerScale,
                        badgeText: "Unresolved comments",
                        severity: .high,
                        category: .prBlocker
                    ))
            }
            if !isDraft,
                health.reviewDecision == .known(.approved),
                health.mergeableState == .known(.clean),
                health.checksState == .known(.passing),
                health.hasUnresolvedReviewThreads != .known(true)
            {
                matchedReadyToMerge = true
                let signal: RankingSignalID = .prAuthoredReadyToMerge
                signals.append(
                    SignalMatch(
                        signalID: signal,
                        weight: signal.baseWeight + shipBoost,
                        badgeText: "Ready to merge",
                        severity: .high,
                        category: .prShip
                    ))
            }
        }
        if item.kind == .pullRequest && item.isOpen && isDraft,
            let health = item.prHealth,
            health.checksState == .known(.passing),
            health.mergeableState != .known(.conflicting),
            health.reviewDecision != .known(.changesRequested),
            health.hasUnresolvedReviewThreads != .known(true),
            !matchedWorkflowApproval,
            item.copilotState != .queued && item.copilotState != .inProgress,
            isUserPR || item.copilotState != nil || item.sources.contains(.ownedRepository)
        {
            matchedDraftReadyForReview = true
            let shipBoost: Double = (policy.preset == .shipMyPRs) ? 15 : 0
            let signal: RankingSignalID = .prDraftReadyForReview
            signals.append(
                SignalMatch(
                    signalID: signal,
                    weight: signal.baseWeight + shipBoost,
                    badgeText: "Draft CI passing",
                    severity: .high,
                    category: .prShip
                ))
        }

        // 3. PR Review Requests (open, non-draft)
        let hasDirectReview = item.sources.contains(.reviewRequestedDirectly)
        let hasTeamReview = item.sources.contains {
            if case .reviewRequestedViaTeam = $0 { return true }
            return false
        }
        if item.kind == .pullRequest && item.isOpen && !isDraft {
            let teamBoost: Double = (policy.preset == .unblockTeam) ? 15 : 0
            let reviewScale: Double = policy.boostMentionsAndReviews ? 1.0 : 0.70
            if hasDirectReview {
                let signal: RankingSignalID = .prReviewRequestedDirect
                signals.append(
                    SignalMatch(
                        signalID: signal,
                        weight: (signal.baseWeight + teamBoost) * reviewScale,
                        badgeText: "Review requested",
                        severity: .high,
                        category: .review
                    ))
            } else if hasTeamReview {
                let signal: RankingSignalID = .prReviewRequestedTeam
                signals.append(
                    SignalMatch(
                        signalID: signal,
                        weight: (signal.baseWeight + teamBoost) * reviewScale,
                        badgeText: "Team review requested",
                        severity: .normal,
                        category: .review
                    ))
            }
        }

        // 4. Direct @mention
        if item.sources.contains(.directMention) && !item.lastActivityByCurrentUser {
            let teamBoost: Double = (policy.preset == .unblockTeam) ? 10 : 0
            let mentionScale: Double = policy.boostMentionsAndReviews ? 1.0 : 0.70
            let signal: RankingSignalID = .mentionDirect
            signals.append(
                SignalMatch(
                    signalID: signal,
                    weight: (signal.baseWeight + teamBoost) * mentionScale,
                    badgeText: "Direct mention",
                    severity: .high,
                    category: .mention
                ))
        }

        // 5. Ownership / Assignment
        let triageIssueBoost: Double = (policy.preset == .inboxTriage) ? 10 : 0
        if item.kind == .issue && item.isOpen && item.sources.contains(.assignedIssue) {
            let signal: RankingSignalID = .issueAssigned
            signals.append(
                SignalMatch(
                    signalID: signal,
                    weight: signal.baseWeight + triageIssueBoost,
                    badgeText: "Assigned to you",
                    severity: .normal,
                    category: .assigned
                ))
        }
        if item.kind == .pullRequest && item.isOpen && item.sources.contains(.assignedPR) && !matchedPRBlocker
            && !matchedDraftReadyForReview
        {
            let signal: RankingSignalID = .prAssignedOpen
            signals.append(
                SignalMatch(
                    signalID: signal,
                    weight: signal.baseWeight + triageIssueBoost,
                    badgeText: "Assigned PR",
                    severity: .normal,
                    category: .assigned
                ))
        }

        // 5b. Open PRs & issues in repositories owned by the user (Personal workspace namespace)
        if item.isOpen && item.sources.contains(.ownedRepository) {
            if item.kind == .pullRequest,
                !matchedPRBlocker,
                !matchedReadyToMerge,
                !matchedDraftReadyForReview,
                !hasDirectReview,
                !hasTeamReview,
                !item.sources.contains(.assignedPR)
            {
                let signal: RankingSignalID = .repoOpenPR
                signals.append(
                    SignalMatch(
                        signalID: signal,
                        weight: signal.baseWeight,
                        badgeText: "Open PR",
                        severity: .normal,
                        category: .repository
                    ))
            } else if item.kind == .issue, !item.sources.contains(.assignedIssue) {
                let signal: RankingSignalID = .repoOpenIssue
                signals.append(
                    SignalMatch(
                        signalID: signal,
                        weight: signal.baseWeight,
                        badgeText: "Open issue",
                        severity: .normal,
                        category: .repository
                    ))
            }
        }

        // 6. Unread notifications (highest-value notification reason)
        let notifReasons: [NotificationReason] = item.sources.compactMap { source in
            if case .unreadNotification(let reason) = source { return reason }
            return nil
        }
        if !notifReasons.isEmpty {
            let triageNotifBoost: Double = (policy.preset == .inboxTriage) ? 15 : 0
            let highValueReasons: Set<NotificationReason> = [
                .author, .comment, .ciActivity, .assign, .mention, .reviewRequested,
            ]
            if notifReasons.contains(where: { highValueReasons.contains($0) }) {
                let signal: RankingSignalID = .notifUnreadAuthorOrComment
                signals.append(
                    SignalMatch(
                        signalID: signal,
                        weight: signal.baseWeight + triageNotifBoost,
                        badgeText: "Unread activity",
                        severity: .normal,
                        category: .notification
                    ))
            } else {
                let signal: RankingSignalID = .notifUnreadSubscribed
                signals.append(
                    SignalMatch(
                        signalID: signal,
                        weight: signal.baseWeight + triageNotifBoost,
                        badgeText: "Subscribed update",
                        severity: .info,
                        category: .notification
                    ))
            }
        }

        // Apply per-signal user priority multipliers (0.1...2.0, default 1.0) before choosing primary signal.
        signals = signals.map { signal in
            let scale = policy.multiplier(for: signal.signalID)
            guard abs(scale - 1.0) > 0.0001 else { return signal }
            return SignalMatch(
                signalID: signal.signalID,
                weight: signal.weight * scale,
                badgeText: signal.badgeText,
                severity: signal.severity,
                category: signal.category
            )
        }

        // Sort matched signals descending by weight (stable on signalID).
        signals.sort { lhs, rhs in
            if abs(lhs.weight - rhs.weight) > 0.001 {
                return lhs.weight > rhs.weight
            }
            return lhs.signalID < rhs.signalID
        }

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
                ))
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
                ))
        }
        let boundedSecondary = min(rawSecondary, Self.secondaryCap)

        // Modifiers & dampeners (§6.2)
        let isEpicSubIssue = epicHierarchy.isSubIssueOfAssignedEpic(item)
        let securityOrBounty = Self.securityOrBountyMarker(for: item)
        let modifiers = evaluateModifiers(
            item: item,
            context: context,
            isUserPR: isUserPR,
            hasDirectReview: hasDirectReview,
            hasTeamReview: hasTeamReview,
            matchedPRBlocker: matchedPRBlocker,
            matchedWorkflowApproval: matchedWorkflowApproval,
            matchedReadyToMerge: matchedReadyToMerge,
            matchedDraftReadyForReview: matchedDraftReadyForReview,
            isEpicSubIssue: isEpicSubIssue,
            securityOrBounty: securityOrBounty
        ).map { component in
            let scale = policy.multiplier(for: component.signalID)
            guard abs(scale - 1.0) > 0.0001 else { return component }
            return ScoreComponent(
                signalID: component.signalID,
                delta: component.delta * scale,
                explanation: component.explanation,
                category: component.category
            )
        }
        let modifiersSum = modifiers.reduce(0) { $0 + $1.delta }
        components.append(contentsOf: modifiers)

        // Time dynamics: freshness + anti-starvation + passive decay (§6.3)
        let rawTimeComponent = evaluateTimeDynamics(
            item: item,
            context: context,
            primarySignalID: primarySignal?.signalID,
            isReviewRequest: (hasDirectReview || hasTeamReview) && item.kind == .pullRequest && !isDraft
        )
        let timeScale = policy.multiplier(for: rawTimeComponent.signalID)
        let timeComponent = ScoreComponent(
            signalID: rawTimeComponent.signalID,
            delta: rawTimeComponent.delta * timeScale,
            explanation: rawTimeComponent.explanation,
            category: rawTimeComponent.category
        )
        if abs(timeComponent.delta) > 0.001 {
            components.append(timeComponent)
        }

        let totalScore = primaryScore + boundedSecondary + modifiersSum + timeComponent.delta

        // Top 1–3 concise UI RankingReasons ordered by impact.
        var reasonCandidates: [(reason: RankingReason, impact: Double)] = signals.enumerated().map { idx, signal in
            let impact = idx == 0 ? signal.weight : signal.weight * Self.secondaryScale
            return (
                RankingReason(badgeText: signal.badgeText, severity: signal.severity, signalID: signal.signalID),
                impact
            )
        }
        if isEpicSubIssue {
            reasonCandidates.append(
                (
                    RankingReason(badgeText: "Epic sub-issue", severity: .normal, signalID: .modEpicSubIssue),
                    RankingSignalID.modEpicSubIssue.baseWeight * policy.multiplier(for: .modEpicSubIssue)
                ))
        }
        if let securityOrBounty {
            reasonCandidates.append(
                (
                    RankingReason(
                        badgeText: securityOrBounty.badgeText,
                        severity: .high,
                        signalID: .modSecurityOrBounty
                    ),
                    RankingSignalID.modSecurityOrBounty.baseWeight * policy.multiplier(for: .modSecurityOrBounty)
                ))
        }
        reasonCandidates.sort { lhs, rhs in
            if abs(lhs.impact - rhs.impact) > 0.001 {
                return lhs.impact > rhs.impact
            }
            return lhs.reason.signalID < rhs.reason.signalID
        }
        var reasons = reasonCandidates.prefix(3).map(\.reason)
        if reasons.isEmpty {
            reasons = [RankingReason(badgeText: "Needs attention", severity: .info, signalID: .fallbackOpen)]
        }

        let ranked = RankedTask(
            item: item,
            primarySignalID: primarySignal?.signalID,
            deterministicScore: totalScore,
            finalScore: totalScore,
            components: components,
            reasons: reasons
        )
        return EvaluatedTask(rankedTask: ranked, primarySignalScore: primaryScore)
    }

    struct SecurityOrBountyMatch: Equatable {
        let badgeText: String
        let explanation: String
    }

    /// Matches whole alphanumeric words `security` or `bounty` in project Status columns or labels
    /// (e.g. `security`, `area: security`, `bug-bounty`, `🔒 Security`, `💰 Bounty`), ignoring substrings like `insecurity`.
    static func securityOrBountyMarker(for item: TaskItem) -> SecurityOrBountyMatch? {
        let candidates =
            (item.workflow?.projectStatuses ?? [])
            + (item.workflow?.labels ?? [])
            + (item.issueMetadata?.labels ?? [])

        var matchedSecurity = false
        var matchedBounty = false
        var firstMarker: String?

        for value in candidates {
            let words = alphanumericWords(in: value)
            let hasSecurity = words.contains("security")
            let hasBounty = words.contains("bounty")
            guard hasSecurity || hasBounty else { continue }
            if firstMarker == nil {
                firstMarker = value
            }
            if hasSecurity { matchedSecurity = true }
            if hasBounty { matchedBounty = true }
        }

        guard let marker = firstMarker else { return nil }
        let badgeText: String
        let prefix: String
        switch (matchedSecurity, matchedBounty) {
        case (true, true):
            badgeText = "Security & bounty"
            prefix = "Security & bounty"
        case (true, false):
            badgeText = "Security"
            prefix = "Security"
        case (false, true):
            badgeText = "Bounty"
            prefix = "Bounty"
        case (false, false):
            return nil
        }
        return SecurityOrBountyMatch(badgeText: badgeText, explanation: "\(prefix): \(marker)")
    }

    private static func alphanumericWords(in text: String) -> Set<String> {
        var words: Set<String> = []
        var current = String.UnicodeScalarView()
        for scalar in text.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.append(scalar)
            } else if !current.isEmpty {
                words.insert(String(current))
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            words.insert(String(current))
        }
        return words
    }

    /// First project status or label marking the task as parked, e.g. `Backlog`, `status: on-hold`, `🧊 Icebox`.
    static func parkedMarker(in workflow: WorkflowMetadata?) -> String? {
        workflowMarker(in: workflow, matching: parkedTerms)
    }

    /// Why the task is blocked: open "blocked by" issues first, then a `blocked` label or project column.
    static func blockedMarker(for item: TaskItem) -> String? {
        if let count = item.issueMetadata?.openBlockerCount, count > 0 {
            return count == 1 ? "Blocked by 1 open issue" : "Blocked by \(count) open issues"
        }
        return workflowMarker(in: item.workflow, matching: blockedTerms).map { "Blocked: \($0)" }
    }

    /// Values are split on `:` and `/`, and a segment matches when its letters and digits equal one of `terms`.
    private static func workflowMarker(in workflow: WorkflowMetadata?, matching terms: Set<String>) -> String? {
        guard let workflow else { return nil }
        return (workflow.projectStatuses + workflow.labels).first { value in
            value.split(whereSeparator: { $0 == ":" || $0 == "/" }).contains { segment in
                terms.contains(normalizedWorkflowTerm(segment))
            }
        }
    }

    private static func normalizedWorkflowTerm(_ text: Substring) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }

    private func evaluateModifiers(
        item: TaskItem,
        context: RankingContext,
        isUserPR: Bool,
        hasDirectReview: Bool,
        hasTeamReview: Bool,
        matchedPRBlocker: Bool,
        matchedWorkflowApproval: Bool,
        matchedReadyToMerge: Bool,
        matchedDraftReadyForReview: Bool,
        isEpicSubIssue: Bool,
        securityOrBounty: SecurityOrBountyMatch?
    ) -> [ScoreComponent] {
        var result: [ScoreComponent] = []

        // 1. Multi-source convergence (+6 per extra independent actionable channel, cap +12)
        let independentChannels = countIndependentActionableChannels(item)
        if independentChannels >= 2 {
            let range = RankingSignalID.modMultiSource.weightRange ?? 6...12
            let bonus = min(Double(independentChannels - 1) * range.lowerBound, range.upperBound)
            result.append(
                ScoreComponent(
                    signalID: .modMultiSource,
                    delta: bonus,
                    explanation: "Multiple signals (\(independentChannels) sources)",
                    category: .modifier
                ))
        }

        // 2. Snooze wake bump (+15 within 2 hours of expiration)
        if let wokeAt = item.snoozeExpiredAt ?? context.recentlyExpiredSnoozeDates[item.canonicalID] {
            let elapsed = context.now.timeIntervalSince(wokeAt)
            if elapsed >= 0 && elapsed <= RankingContext.defaultSnoozeWakeWindow {
                result.append(
                    ScoreComponent(
                        signalID: .modSnoozeWoke,
                        delta: RankingSignalID.modSnoozeWoke.baseWeight,
                        explanation: "Snooze expired",
                        category: .modifier
                    ))
            }
        }

        // 3. Small PR quick-win (+8 for review requests <= 150 lines changed)
        if hasDirectReview || hasTeamReview,
            let add = item.prHealth?.additions,
            let del = item.prHealth?.deletions,
            (add + del) <= 150
        {
            result.append(
                ScoreComponent(
                    signalID: .modSmallPRQuickWin,
                    delta: RankingSignalID.modSmallPRQuickWin.baseWeight,
                    explanation: "Quick small PR review",
                    category: .modifier
                ))
        }

        // 4. Sub-issue of an open epic assigned to the user (+10)
        if isEpicSubIssue {
            result.append(
                ScoreComponent(
                    signalID: .modEpicSubIssue,
                    delta: RankingSignalID.modEpicSubIssue.baseWeight,
                    explanation: "Sub-issue of assigned epic",
                    category: .modifier
                ))
        }

        // Security or bounty boost (+25): a security/bounty label or Projects (v2) Status column
        if let securityOrBounty {
            result.append(
                ScoreComponent(
                    signalID: .modSecurityOrBounty,
                    delta: RankingSignalID.modSecurityOrBounty.baseWeight,
                    explanation: securityOrBounty.explanation,
                    category: .modifier
                ))
        }

        // 4. Draft PR dampener (-35; skipped when CI is passing and ready to mark ready, or workflows await approval)
        if item.prHealth?.isDraft == true && !matchedWorkflowApproval && !matchedDraftReadyForReview {
            result.append(
                ScoreComponent(
                    signalID: .modDraftPR,
                    delta: RankingSignalID.modDraftPR.baseWeight,
                    explanation: "Draft PR",
                    category: .modifier
                ))
        }

        // Parked-work dampener (-30): a label or project column such as Backlog, Icebox, or On hold
        if let marker = Self.parkedMarker(in: item.workflow) {
            result.append(
                ScoreComponent(
                    signalID: .modParked,
                    delta: RankingSignalID.modParked.baseWeight,
                    explanation: "Parked: \(marker)",
                    category: .modifier
                ))
        }

        // Blocked-work dampener (-30): open "blocked by" issues, or a `blocked` label or project column
        if let marker = Self.blockedMarker(for: item) {
            result.append(
                ScoreComponent(
                    signalID: .modBlocked,
                    delta: RankingSignalID.modBlocked.baseWeight,
                    explanation: marker,
                    category: .modifier
                ))
        }

        // 5. Bot author dampener (-20, never applied to Copilot cloud agent tasks or PRs awaiting workflow approval)
        if item.isAuthorBot && item.copilotState == nil && !matchedWorkflowApproval {
            result.append(
                ScoreComponent(
                    signalID: .modBotAuthor,
                    delta: RankingSignalID.modBotAuthor.baseWeight,
                    explanation: "Bot-authored",
                    category: .modifier
                ))
        }

        // 6. Self-last-actor dampener (-25 when waiting on someone else with no active blocker/Copilot action)
        let hasActionableCopilot =
            item.copilotState == .waitingForUser
            || item.copilotState == .completed
            || item.copilotState == .failed
            || item.copilotState == .timedOut
        if item.lastActivityByCurrentUser && !matchedPRBlocker && !matchedReadyToMerge && !matchedDraftReadyForReview
            && !hasActionableCopilot
        {
            result.append(
                ScoreComponent(
                    signalID: .modSelfLastActor,
                    delta: RankingSignalID.modSelfLastActor.baseWeight,
                    explanation: "Waiting on reply",
                    category: .modifier
                ))
        }

        // 7. Review requested on someone else's PR whose CI is failing (-15 unless directly mentioned)
        if hasDirectReview || hasTeamReview,
            !isUserPR,
            case .known(.failing) = item.prHealth?.checksState,
            !item.sources.contains(.directMention)
        {
            result.append(
                ScoreComponent(
                    signalID: .modReviewCIFailing,
                    delta: RankingSignalID.modReviewCIFailing.baseWeight,
                    explanation: "Author's CI is failing",
                    category: .modifier
                ))
        }

        return result
    }

    private func evaluateTimeDynamics(
        item: TaskItem,
        context: RankingContext,
        primarySignalID: RankingSignalID?,
        isReviewRequest: Bool
    ) -> ScoreComponent {
        let referenceDate = item.lastHumanActivityAt ?? item.updatedAt
        let age = max(context.now.timeIntervalSince(referenceDate), 0)

        var total: Double = 0
        var notes: [String] = []

        // 1. Freshness boost (0 to +15)
        let freshness: Double
        if age <= 3_600 {
            freshness = 15
        } else if age <= 21_600 {
            freshness = 10
        } else if age <= 86_400 {
            freshness = 5
        } else if age <= 259_200 {
            freshness = 2
        } else {
            freshness = 0
        }
        if freshness > 0 {
            total += freshness
            notes.append("recent")
        }

        // 2. Anti-starvation for overdue review requests (> 48h: +3/day, cap +12)
        if isReviewRequest && age > 172_800 {
            let daysOverdue = (age - 172_800) / 86_400
            let agingBoost = min(daysOverdue * 3.0, 12.0)
            total += agingBoost
            notes.append("overdue review")
        }

        // 3. Stale assigned issue decay (> 14 days untouched without direct mention: -5)
        if item.kind == .issue,
            item.sources.contains(.assignedIssue),
            !item.sources.contains(.directMention),
            age > 1_209_600
        {
            total -= 5
            notes.append("stale backlog")
        }

        // 4. Passive subscribed notification decay (> 3 days: -3/day down to -15)
        if primarySignalID == .notifUnreadSubscribed && age > 259_200 {
            let daysStale = (age - 259_200) / 86_400
            let decay = min(daysStale * 3.0, 15.0)
            total -= decay
            notes.append("aging notification")
        }

        let bounds = RankingSignalID.timeAdjustment.weightRange ?? (-15)...18
        let clamped = min(max(total, bounds.lowerBound), bounds.upperBound)
        return ScoreComponent(
            signalID: .timeAdjustment,
            delta: clamped,
            explanation: notes.isEmpty ? "Time neutral" : notes.joined(separator: ", "),
            category: .time
        )
    }

    // MARK: - Stage 6.4: Deterministic Tie-Breaking

    private func compare(_ lhs: EvaluatedTask, _ rhs: EvaluatedTask) -> Bool {
        if abs(lhs.rankedTask.finalScore - rhs.rankedTask.finalScore) > 0.001 {
            return lhs.rankedTask.finalScore > rhs.rankedTask.finalScore
        }
        if abs(lhs.primarySignalScore - rhs.primarySignalScore) > 0.001 {
            return lhs.primarySignalScore > rhs.primarySignalScore
        }
        if lhs.rankedTask.item.isAuthorBot != rhs.rankedTask.item.isAuthorBot {
            return !lhs.rankedTask.item.isAuthorBot
        }
        let lDate = lhs.rankedTask.item.lastHumanActivityAt ?? lhs.rankedTask.item.updatedAt
        let rDate = rhs.rankedTask.item.lastHumanActivityAt ?? rhs.rankedTask.item.updatedAt
        if lDate != rDate {
            return lDate > rDate
        }
        if let lDiff = diffSize(for: lhs.rankedTask.item),
            let rDiff = diffSize(for: rhs.rankedTask.item),
            lDiff != rDiff
        {
            return lDiff < rDiff
        }
        return lhs.rankedTask.item.canonicalID < rhs.rankedTask.item.canonicalID
    }

    // MARK: - Helpers

    private func isAuthoredOrAssignedPR(_ item: TaskItem, currentUserLogin: String) -> Bool {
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

    private func diffSize(for item: TaskItem) -> Int? {
        guard let add = item.prHealth?.additions, let del = item.prHealth?.deletions else { return nil }
        return add + del
    }

    private func countIndependentActionableChannels(_ item: TaskItem) -> Int {
        var channels = Set<String>()
        for source in item.sources {
            switch source {
            case .authoredPR, .assignedPR: channels.insert("pr_owner")
            case .assignedIssue: channels.insert("issue_owner")
            case .reviewRequestedDirectly, .reviewRequestedViaTeam: channels.insert("review")
            case .directMention: channels.insert("mention")
            case .unreadNotification: channels.insert("notification")
            case .copilotAgentTask: channels.insert("copilot")
            case .ownedRepository: break
            }
        }
        return channels.count
    }
}
