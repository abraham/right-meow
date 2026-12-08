import Foundation

// MARK: - Stage 5: Modifiers, Workflow Markers & Time Dynamics

extension RuleBasedPrioritizer {
    struct SecurityOrBountyMatch: Equatable {
        let badgeText: String
        let explanation: String
    }

    struct ModifierMatch {
        let component: ScoreComponent
        let reason: RankingReason?
        let isDampener: Bool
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

    func evaluateModifiers(
        facts: EvaluatedFacts,
        context: RankingContext,
        policy: RankingPolicy
    ) -> [ModifierMatch] {
        let item = facts.item
        var result: [ModifierMatch] = []

        func appendModifier(
            _ signalID: RankingSignalID,
            rawDelta: Double? = nil,
            explanation: String,
            badgeText: String? = nil,
            severity: ReasonSeverity = .normal
        ) {
            let baseDelta = rawDelta ?? signalID.baseWeight
            let scaledDelta = baseDelta * policy.multiplier(for: signalID)
            let component = ScoreComponent(
                signalID: signalID,
                delta: scaledDelta,
                explanation: explanation,
                category: .modifier
            )
            let reason = badgeText.map {
                RankingReason(badgeText: $0, severity: severity, signalID: signalID)
            }
            result.append(ModifierMatch(component: component, reason: reason, isDampener: scaledDelta < 0))
        }

        // 1. Multi-source convergence (+6 per extra independent actionable channel, cap +12)
        let independentChannels = countIndependentActionableChannels(item)
        if independentChannels >= 2 {
            let range = RankingSignalID.modMultiSource.weightRange ?? 6...12
            let bonus = min(Double(independentChannels - 1) * range.lowerBound, range.upperBound)
            appendModifier(
                .modMultiSource,
                rawDelta: bonus,
                explanation: "Multiple signals (\(independentChannels) sources)"
            )
        }

        // 2. Snooze wake bump (+15 within 2 hours of expiration)
        if let wokeAt = item.snoozeExpiredAt ?? context.recentlyExpiredSnoozeDates[item.canonicalID] {
            let elapsed = context.now.timeIntervalSince(wokeAt)
            if elapsed >= 0 && elapsed <= RankingContext.defaultSnoozeWakeWindow {
                appendModifier(
                    .modSnoozeWoke,
                    explanation: "Snooze expired",
                    badgeText: "Snooze expired",
                    severity: .normal
                )
            }
        }

        // 3. Small PR quick-win (+8 for review requests <= 150 lines changed)
        if facts.hasDirectReview || facts.hasTeamReview,
            let add = item.prHealth?.additions,
            let del = item.prHealth?.deletions,
            (add + del) <= 150
        {
            appendModifier(.modSmallPRQuickWin, explanation: "Quick small PR review")
        }

        // 4. Sub-issue of an open epic assigned to the user (+10)
        if facts.isEpicSubIssue {
            appendModifier(
                .modEpicSubIssue,
                explanation: "Sub-issue of assigned epic",
                badgeText: "Epic sub-issue",
                severity: .normal
            )
        }

        // 5. Security or bounty boost (+25): a security/bounty label or Projects (v2) Status column
        if let securityOrBounty = facts.securityOrBounty {
            appendModifier(
                .modSecurityOrBounty,
                explanation: securityOrBounty.explanation,
                badgeText: securityOrBounty.badgeText,
                severity: .high
            )
        }

        // 6. Draft PR dampener (-35; skipped when CI is passing and ready to mark ready, or workflows await approval)
        if facts.isDraft && !facts.matchedWorkflowApproval && !facts.matchedDraftReadyForReview {
            appendModifier(.modDraftPR, explanation: "Draft PR")
        }

        // 7. Parked-work dampener (-30): a label or project column such as Backlog, Icebox, or On hold
        if let marker = Self.parkedMarker(in: item.workflow) {
            appendModifier(
                .modParked,
                explanation: "Parked: \(marker)",
                badgeText: "Parked",
                severity: .info
            )
        }

        // 8. Blocked-work dampener (-30): open "blocked by" issues, or a `blocked` label or project column
        if let marker = Self.blockedMarker(for: item) {
            appendModifier(
                .modBlocked,
                explanation: marker,
                badgeText: "Blocked",
                severity: .info
            )
        }

        // 9. Bot author dampener (-20, never applied to Copilot cloud agent tasks or PRs awaiting workflow approval)
        if item.isAuthorBot && item.copilotState == nil && !facts.matchedWorkflowApproval {
            appendModifier(.modBotAuthor, explanation: "Bot-authored")
        }

        // 10. Self-last-actor dampener (-25 when waiting on someone else with no active blocker/Copilot action)
        let hasActionableCopilot =
            item.copilotState == .waitingForUser
            || item.copilotState == .completed
            || item.copilotState == .failed
            || item.copilotState == .timedOut
        if item.lastActivityByCurrentUser
            && !facts.matchedPRBlocker
            && !facts.matchedReadyToMerge
            && !facts.matchedDraftReadyForReview
            && !hasActionableCopilot
        {
            appendModifier(.modSelfLastActor, explanation: "Waiting on reply")
        }

        // 11. Review requested on someone else's PR whose CI is failing (-15 unless directly mentioned)
        if facts.hasDirectReview || facts.hasTeamReview,
            !facts.isUserPR,
            case .known(.failing) = item.prHealth?.checksState,
            !item.sources.contains(.directMention)
        {
            appendModifier(.modReviewCIFailing, explanation: "Author's CI is failing")
        }

        return result
    }

    func evaluateTimeDynamics(
        facts: EvaluatedFacts,
        context: RankingContext,
        primarySignalID: RankingSignalID?,
        policy: RankingPolicy
    ) -> ScoreComponent {
        let item = facts.item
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
        if facts.isOpenNonDraftReviewRequest && age > 172_800 {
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
        let scaled = clamped * policy.multiplier(for: .timeAdjustment)
        return ScoreComponent(
            signalID: .timeAdjustment,
            delta: scaled,
            explanation: notes.isEmpty ? "Time neutral" : notes.joined(separator: ", "),
            category: .time
        )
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
