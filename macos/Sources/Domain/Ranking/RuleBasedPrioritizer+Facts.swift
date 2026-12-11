import Foundation

// MARK: - Stage 4: Per-Task Facts Shared by Eligibility, Signals, Modifiers & Time Dynamics

extension RuleBasedPrioritizer {
    /// Kanban labels and project columns that mean "not now", in `normalizedWorkflowTerm` form.
    static let parkedTerms: Set<String> = ["backlog", "icebox", "someday", "later", "onhold"]
    static let blockedTerms: Set<String> = ["blocked"]

    enum ReviewRequest {
        case direct
        /// Requested only through a team; a direct request takes precedence.
        case team
    }

    /// Blocker and ship-readiness facts for an open pull request with known health.
    struct PRFacts {
        let workflowsAwaitingApproval: Int
        // Merge conflict, failing checks, review feedback, and ready-to-merge only apply to the user's own PRs.
        let hasMergeConflict: Bool
        let failingCheckCount: Int?
        let hasChangesRequested: Bool
        /// Unresolved review threads without a "changes requested" decision, which takes precedence.
        let hasUnresolvedThreads: Bool
        let isReadyToMerge: Bool
        let isDraftReadyForReview: Bool

        var isAwaitingWorkflowApproval: Bool { workflowsAwaitingApproval > 0 }

        var hasBlocker: Bool {
            isAwaitingWorkflowApproval || hasMergeConflict || failingCheckCount != nil || hasChangesRequested
                || hasUnresolvedThreads
        }
    }

    struct SecurityOrBountyMatch: Equatable {
        let badgeText: String
        let explanation: String
    }

    /// Facts derived once per task so every stage reads the same answers.
    struct TaskFacts {
        let item: TaskItem
        let isUserPR: Bool
        let isDraft: Bool
        let reviewRequest: ReviewRequest?
        /// `nil` unless the task is an open pull request with known health.
        let pr: PRFacts?
        /// Whether PR health shows any blocker, whoever authored the PR. Broader than `pr?.hasBlocker`;
        /// only the draft-PR eligibility gate uses it.
        let prHealthShowsBlocker: Bool
        /// Copilot is waiting for the user, finished, failed, or timed out.
        let hasActionableCopilot: Bool
        let isEpicSubIssue: Bool
        let securityOrBounty: SecurityOrBountyMatch?
        let parkedMarker: String?
        let blockedMarker: String?

        var hasPRBlocker: Bool { pr?.hasBlocker ?? false }
        var isAwaitingWorkflowApproval: Bool { pr?.isAwaitingWorkflowApproval ?? false }
        var isReadyToMerge: Bool { pr?.isReadyToMerge ?? false }
        var isDraftReadyForReview: Bool { pr?.isDraftReadyForReview ?? false }

        var isOpenNonDraftReviewRequest: Bool {
            reviewRequest != nil && item.kind == .pullRequest && !isDraft
        }
    }

    func makeFacts(for item: TaskItem, context: RankingContext, epicHierarchy: EpicHierarchyIndex) -> TaskFacts {
        let isUserPR = isAuthoredOrAssignedPR(item, currentUserLogin: context.currentUserLogin)
        let isDraft = item.prHealth?.isDraft ?? false
        let reviewRequest: ReviewRequest? =
            if item.sources.contains(.reviewRequestedDirectly) {
                .direct
            } else if item.sources.contains(where: {
                if case .reviewRequestedViaTeam = $0 { return true }
                return false
            }) {
                .team
            } else {
                nil
            }
        let copilotState = item.copilotState
        return TaskFacts(
            item: item,
            isUserPR: isUserPR,
            isDraft: isDraft,
            reviewRequest: reviewRequest,
            pr: Self.makePRFacts(for: item, isUserPR: isUserPR, isDraft: isDraft),
            prHealthShowsBlocker: Self.prHealthShowsBlocker(item.prHealth),
            hasActionableCopilot: copilotState == .waitingForUser || copilotState == .completed
                || copilotState == .failed || copilotState == .timedOut,
            isEpicSubIssue: epicHierarchy.isSubIssueOfAssignedEpic(item),
            securityOrBounty: Self.securityOrBountyMarker(for: item),
            parkedMarker: Self.parkedMarker(in: item.workflow),
            blockedMarker: Self.blockedMarker(for: item)
        )
    }

    func isAuthoredOrAssignedPR(_ item: TaskItem, currentUserLogin: String) -> Bool {
        item.sources.contains(.authoredPR)
            || item.sources.contains(.assignedPR)
            || item.authorLogin.caseInsensitiveCompare(currentUserLogin) == .orderedSame
    }

    private static func makePRFacts(for item: TaskItem, isUserPR: Bool, isDraft: Bool) -> PRFacts? {
        guard item.kind == .pullRequest, item.isOpen, let health = item.prHealth else { return nil }
        let hasConflict = health.mergeableState == .known(.conflicting)
        let hasChangesRequested = health.reviewDecision == .known(.changesRequested)
        let hasUnresolvedThreads = health.hasUnresolvedReviewThreads == .known(true)
        let checksPassing = health.checksState == .known(.passing)
        let failingCheckCount: Int? =
            if case .known(.failing(let count)) = health.checksState { count } else { nil }

        let isReadyToMerge =
            isUserPR && !isDraft
            && health.reviewDecision == .known(.approved)
            && health.mergeableState == .known(.clean)
            && checksPassing
            && !hasUnresolvedThreads
        let isDraftReadyForReview =
            isDraft && checksPassing
            && !hasConflict && !hasChangesRequested && !hasUnresolvedThreads
            && health.workflowsAwaitingApprovalCount == 0
            && item.copilotState != .queued && item.copilotState != .inProgress
            && (isUserPR || item.copilotState != nil || item.sources.contains(.ownedRepository))

        return PRFacts(
            workflowsAwaitingApproval: health.workflowsAwaitingApprovalCount,
            hasMergeConflict: isUserPR && hasConflict,
            failingCheckCount: isUserPR ? failingCheckCount : nil,
            hasChangesRequested: isUserPR && hasChangesRequested,
            hasUnresolvedThreads: isUserPR && !hasChangesRequested && hasUnresolvedThreads,
            isReadyToMerge: isReadyToMerge,
            isDraftReadyForReview: isDraftReadyForReview
        )
    }

    private static func prHealthShowsBlocker(_ health: PRHealth?) -> Bool {
        guard let health else { return false }
        if health.workflowsAwaitingApprovalCount > 0 { return true }
        if health.mergeableState == .known(.conflicting) { return true }
        if case .known(.failing) = health.checksState { return true }
        if health.reviewDecision == .known(.changesRequested) { return true }
        if health.hasUnresolvedReviewThreads == .known(true) { return true }
        return false
    }

    // MARK: - Epic Hierarchy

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
    func buildEpicHierarchy(from items: [TaskItem], scope: WorkspaceScope) -> EpicHierarchyIndex {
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

    // MARK: - Workflow Markers (Labels & Projects v2 Status Columns)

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
        let label: String
        switch (matchedSecurity, matchedBounty) {
        case (true, true): label = "Security & bounty"
        case (true, false): label = "Security"
        case (false, true): label = "Bounty"
        case (false, false): return nil
        }
        return SecurityOrBountyMatch(badgeText: label, explanation: "\(label): \(marker)")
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
}
