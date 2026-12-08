import Foundation

/// Pure, order-independent canonical deduplicator merging GitHub issues, PRs, notifications,
/// mentions, and linked Copilot cloud agent sessions while preserving merged `TaskSource` provenance.
package struct TaskDeduplicator: Sendable {
    package init() {}

    package func deduplicate(_ items: [TaskItem]) -> [TaskItem] {
        assertNotMainThread()
        guard !items.isEmpty else { return [] }

        var grouped: [DeduplicationKey: [TaskItem]] = [:]
        for item in items {
            let key = deduplicationKey(for: item)
            grouped[key, default: []].append(normalize(item, for: key))
        }

        var merged: [TaskItem] = []
        merged.reserveCapacity(grouped.count)
        for (key, group) in grouped {
            let ordered = group.sorted { lhs, rhs in
                let lf = entityFidelity(lhs)
                let rf = entityFidelity(rhs)
                if lf != rf { return lf > rf }
                let la = authorFidelity(lhs)
                let ra = authorFidelity(rhs)
                if la != ra { return la > ra }
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.canonicalID < rhs.canonicalID
            }
            var acc = ordered[0]
            for next in ordered.dropFirst() {
                acc = merge(acc, with: next, key: key)
            }
            merged.append(acc)
        }

        return merged.sorted { $0.canonicalID < $1.canonicalID }
    }

    // MARK: - Canonical Key Derivation

    private enum DeduplicationKey: Hashable {
        /// Shared namespace for issues, PRs, issue/PR notifications, and PR-linked Copilot sessions.
        case repoItem(ownerLower: String, repoLower: String, number: Int)
        /// Standalone Copilot session without a linked PR yet.
        case copilotSession(taskID: String)
        /// Standalone notification (e.g. Discussion or Release) with no resolvable issue/PR number.
        case notificationThread(threadID: String)
        /// Fallback for any other unique canonical ID.
        case raw(String)
    }

    private func deduplicationKey(for item: TaskItem) -> DeduplicationKey {
        let ownerLower = item.repoOwner.lowercased()
        let repoLower = item.repoName.lowercased()

        // Linked PR number always unifies Copilot sessions with their target PR.
        if let linkedPR = item.linkedPRNumber {
            return .repoItem(ownerLower: ownerLower, repoLower: repoLower, number: linkedPR)
        }
        if let number = item.number, item.kind == .pullRequest || item.kind == .issue {
            return .repoItem(ownerLower: ownerLower, repoLower: repoLower, number: number)
        }
        if item.kind == .copilotSession {
            if let taskID = copilotTaskID(from: item) {
                return .copilotSession(taskID: taskID)
            }
            return .raw(item.canonicalID.rawValue.lowercased())
        }
        if let threadID = item.notificationThreadID, !threadID.isEmpty {
            return .notificationThread(threadID: threadID)
        }
        return .raw(item.canonicalID.rawValue.lowercased())
    }

    private func copilotTaskID(from item: TaskItem) -> String? {
        for source in item.sources {
            if case .copilotAgentTask(let taskID) = source {
                return taskID
            }
        }
        if item.canonicalID.rawValue.hasPrefix("copilot:") {
            return String(item.canonicalID.rawValue.dropFirst("copilot:".count))
        }
        return nil
    }

    private func canonicalID(for kind: TaskKind, key: DeduplicationKey, fallback: TaskCanonicalID) -> TaskCanonicalID {
        switch key {
        case .repoItem(let ownerLower, let repoLower, let number):
            let prefix = (kind == .pullRequest) ? "pr" : "issue"
            return TaskCanonicalID("\(prefix):\(ownerLower)/\(repoLower)#\(number)")
        case .copilotSession(let taskID):
            return TaskCanonicalID("copilot:\(taskID)")
        case .notificationThread(let threadID):
            return TaskCanonicalID("notif:\(threadID)")
        case .raw:
            return fallback
        }
    }

    private func normalize(_ item: TaskItem, for key: DeduplicationKey) -> TaskItem {
        let resolvedKind: TaskKind = (item.linkedPRNumber != nil) ? .pullRequest : item.kind
        let resolvedNumber = item.linkedPRNumber ?? item.number
        let resolvedID = canonicalID(for: resolvedKind, key: key, fallback: item.canonicalID)
        guard resolvedID != item.canonicalID || resolvedKind != item.kind || resolvedNumber != item.number else {
            return item
        }
        return TaskItem(
            canonicalID: resolvedID,
            repoOwner: item.repoOwner,
            repoName: item.repoName,
            kind: resolvedKind,
            number: resolvedNumber,
            title: item.title,
            url: item.url,
            authorLogin: item.authorLogin,
            authorAvatarURL: item.authorAvatarURL,
            isAuthorBot: item.isAuthorBot,
            sources: item.sources,
            isOpen: item.isOpen,
            updatedAt: item.updatedAt,
            lastHumanActivityAt: item.lastHumanActivityAt,
            lastActivityByCurrentUser: item.lastActivityByCurrentUser,
            prHealth: item.prHealth,
            issueMetadata: resolvedKind == .issue ? item.issueMetadata : nil,
            workflow: item.workflow,
            copilotState: item.copilotState,
            linkedPRNumber: item.linkedPRNumber,
            linkedIssueNumber: item.linkedIssueNumber,
            notificationThreadID: item.notificationThreadID,
            snoozeExpiredAt: item.snoozeExpiredAt
        )
    }

    // MARK: - Commutative Field Merging

    private func merge(_ lhs: TaskItem, with rhs: TaskItem, key: DeduplicationKey) -> TaskItem {
        let resolvedKind = pickRicherKind(lhs, rhs)
        let resolvedNumber = lhs.linkedPRNumber ?? rhs.linkedPRNumber ?? lhs.number ?? rhs.number
        let resolvedID = canonicalID(for: resolvedKind, key: key, fallback: lhs.canonicalID)

        let primary = pickPrimaryEntity(lhs, rhs)
        let authorSource = pickBestAuthor(lhs, rhs)
        let url = pickBestURL(lhs, rhs, resolvedKind: resolvedKind)
        let title = pickBestTitle(lhs, rhs)
        let isOpen = pickBestIsOpen(lhs, rhs)
        let prHealth = mergePRHealth(lhs.prHealth, lhsDate: lhs.updatedAt, rhs.prHealth, rhsDate: rhs.updatedAt)
        let issueMetadata: IssueMetadata? =
            resolvedKind == .issue
            ? mergeIssueMetadata(lhs.issueMetadata, lhsDate: lhs.updatedAt, rhs.issueMetadata, rhsDate: rhs.updatedAt)
            : nil
        let workflow = mergeWorkflow(lhs.workflow, lhsDate: lhs.updatedAt, rhs.workflow, rhsDate: rhs.updatedAt)
        let copilotState = pickHigherPriorityCopilotState(lhs.copilotState, rhs.copilotState)

        let lastHumanActivityAt = [lhs.lastHumanActivityAt, rhs.lastHumanActivityAt].compactMap { $0 }.max()
        let lastActivityByCurrentUser = pickLastActivityByCurrentUser(lhs, rhs)

        let authorAvatarURL: URL? =
            if let preferred = authorSource.authorAvatarURL {
                preferred
            } else if lhs.authorLogin.caseInsensitiveCompare(rhs.authorLogin) == .orderedSame {
                lhs.authorAvatarURL ?? rhs.authorAvatarURL
            } else {
                nil
            }

        return TaskItem(
            canonicalID: resolvedID,
            repoOwner: primary.repoOwner,
            repoName: primary.repoName,
            kind: resolvedKind,
            number: resolvedNumber,
            title: title,
            url: url,
            authorLogin: authorSource.authorLogin,
            authorAvatarURL: authorAvatarURL,
            isAuthorBot: authorSource.isAuthorBot,
            sources: lhs.sources.union(rhs.sources),
            isOpen: isOpen,
            updatedAt: max(lhs.updatedAt, rhs.updatedAt),
            lastHumanActivityAt: lastHumanActivityAt,
            lastActivityByCurrentUser: lastActivityByCurrentUser,
            prHealth: prHealth,
            issueMetadata: issueMetadata,
            workflow: workflow,
            copilotState: copilotState,
            linkedPRNumber: lhs.linkedPRNumber ?? rhs.linkedPRNumber,
            linkedIssueNumber: lhs.linkedIssueNumber ?? rhs.linkedIssueNumber,
            notificationThreadID: lhs.notificationThreadID ?? rhs.notificationThreadID,
            snoozeExpiredAt: [lhs.snoozeExpiredAt, rhs.snoozeExpiredAt].compactMap { $0 }.max()
        )
    }

    private func kindRank(_ kind: TaskKind) -> Int {
        switch kind {
        case .pullRequest: 4
        case .issue: 3
        case .copilotSession: 2
        case .notificationOnly: 1
        }
    }

    private func pickRicherKind(_ lhs: TaskItem, _ rhs: TaskItem) -> TaskKind {
        if lhs.linkedPRNumber != nil || rhs.linkedPRNumber != nil {
            return .pullRequest
        }
        return kindRank(lhs.kind) >= kindRank(rhs.kind) ? lhs.kind : rhs.kind
    }

    private func isNotificationOnlyOrigin(_ item: TaskItem) -> Bool {
        item.authorLogin.caseInsensitiveCompare("github") == .orderedSame
            && item.prHealth == nil
            && item.issueMetadata == nil
            && item.copilotState == nil
    }

    private func isCopilotOnlyOrigin(_ item: TaskItem) -> Bool {
        guard item.copilotState != nil,
            item.prHealth == nil,
            item.issueMetadata == nil,
            item.workflow == nil
        else {
            return false
        }
        let onlyCopilotOrNotificationSources = item.sources.allSatisfy {
            switch $0 {
            case .copilotAgentTask, .unreadNotification: true
            default: false
            }
        }
        return onlyCopilotOrNotificationSources
            || item.authorLogin.caseInsensitiveCompare("copilot-swe-agent[bot]") == .orderedSame
    }

    private func entityFidelity(_ item: TaskItem) -> Int {
        if item.prHealth != nil { return 4 }
        if !isNotificationOnlyOrigin(item) && !isCopilotOnlyOrigin(item) { return 3 }
        if isCopilotOnlyOrigin(item) { return 2 }
        return 1
    }

    private func pickPrimaryEntity(_ lhs: TaskItem, _ rhs: TaskItem) -> TaskItem {
        let lf = entityFidelity(lhs)
        let rf = entityFidelity(rhs)
        if lf != rf { return lf > rf ? lhs : rhs }
        return pickNewer(lhs, rhs)
    }

    private func pickNewer(_ lhs: TaskItem, _ rhs: TaskItem) -> TaskItem {
        if lhs.updatedAt != rhs.updatedAt {
            return lhs.updatedAt > rhs.updatedAt ? lhs : rhs
        }
        return lhs.canonicalID <= rhs.canonicalID ? lhs : rhs
    }

    private func pickBestAuthor(_ lhs: TaskItem, _ rhs: TaskItem) -> TaskItem {
        let lf = authorFidelity(lhs)
        let rf = authorFidelity(rhs)
        if lf != rf { return lf > rf ? lhs : rhs }
        return pickNewer(lhs, rhs)
    }

    private func authorFidelity(_ item: TaskItem) -> Int {
        let lower = item.authorLogin.lowercased()
        if lower == "github" || lower == "unknown" || lower.isEmpty { return 1 }
        if isCopilotOnlyOrigin(item) { return 2 }
        return 3
    }

    private func pickBestTitle(_ lhs: TaskItem, _ rhs: TaskItem) -> String {
        let lp = titlePriority(lhs)
        let rp = titlePriority(rhs)
        if lp != rp { return lp > rp ? lhs.title : rhs.title }
        return pickNewer(lhs, rhs).title
    }

    private func titlePriority(_ item: TaskItem) -> Int {
        if item.title.isEmpty || item.title == "Copilot cloud agent task" { return 0 }
        return entityFidelity(item)
    }

    private func pickBestURL(_ lhs: TaskItem, _ rhs: TaskItem, resolvedKind: TaskKind) -> URL {
        let lScore = urlScore(lhs.url, resolvedKind: resolvedKind, fidelity: entityFidelity(lhs))
        let rScore = urlScore(rhs.url, resolvedKind: resolvedKind, fidelity: entityFidelity(rhs))
        if lScore != rScore { return lScore > rScore ? lhs.url : rhs.url }
        return pickNewer(lhs, rhs).url
    }

    private func urlScore(_ url: URL, resolvedKind: TaskKind, fidelity: Int) -> Int {
        let path = url.path.lowercased()
        var score = fidelity
        if resolvedKind == .pullRequest && path.contains("/pull/") { score += 10 }
        if resolvedKind == .issue && path.contains("/issues/") { score += 10 }
        if path.contains("/copilot/tasks/") { score -= 2 }
        return score
    }

    private func pickBestIsOpen(_ lhs: TaskItem, _ rhs: TaskItem) -> Bool {
        let lf = entityFidelity(lhs)
        let rf = entityFidelity(rhs)
        if lf != rf { return lf > rf ? lhs.isOpen : rhs.isOpen }
        return pickNewer(lhs, rhs).isOpen
    }

    private func pickLastActivityByCurrentUser(_ lhs: TaskItem, _ rhs: TaskItem) -> Bool {
        let lAuthentic = !isNotificationOnlyOrigin(lhs) && !isCopilotOnlyOrigin(lhs)
        let rAuthentic = !isNotificationOnlyOrigin(rhs) && !isCopilotOnlyOrigin(rhs)
        if lAuthentic != rAuthentic {
            return lAuthentic ? lhs.lastActivityByCurrentUser : rhs.lastActivityByCurrentUser
        }
        let lDate = lhs.lastHumanActivityAt ?? lhs.updatedAt
        let rDate = rhs.lastHumanActivityAt ?? rhs.updatedAt
        if lDate != rDate {
            return lDate > rDate ? lhs.lastActivityByCurrentUser : rhs.lastActivityByCurrentUser
        }
        return lhs.lastActivityByCurrentUser || rhs.lastActivityByCurrentUser
    }

    private func mergePRHealth(
        _ lhs: PRHealth?,
        lhsDate: Date,
        _ rhs: PRHealth?,
        rhsDate: Date
    ) -> PRHealth? {
        switch (lhs, rhs) {
        case (nil, nil):
            return nil
        case (let l?, nil):
            return l
        case (nil, let r?):
            return r
        case (let l?, let r?):
            let preferRight = rhsDate > lhsDate
            let workflowsAwaitingApprovalCount: Int =
                if lhsDate != rhsDate {
                    preferRight ? r.workflowsAwaitingApprovalCount : l.workflowsAwaitingApprovalCount
                } else {
                    max(l.workflowsAwaitingApprovalCount, r.workflowsAwaitingApprovalCount)
                }
            return PRHealth(
                isDraft: preferRight ? r.isDraft : l.isDraft,
                mergeableState: mergeAvailability(l.mergeableState, r.mergeableState, preferRight: preferRight),
                checksState: mergeAvailability(l.checksState, r.checksState, preferRight: preferRight),
                reviewDecision: mergeAvailability(l.reviewDecision, r.reviewDecision, preferRight: preferRight),
                hasUnresolvedReviewThreads: mergeAvailability(
                    l.hasUnresolvedReviewThreads,
                    r.hasUnresolvedReviewThreads,
                    preferRight: preferRight
                ),
                additions: preferRight ? (r.additions ?? l.additions) : (l.additions ?? r.additions),
                deletions: preferRight ? (r.deletions ?? l.deletions) : (l.deletions ?? r.deletions),
                workflowsAwaitingApprovalCount: workflowsAwaitingApprovalCount
            )
        }
    }

    private func mergeAvailability<T: Equatable & Sendable>(
        _ lhs: SignalAvailability<T>,
        _ rhs: SignalAvailability<T>,
        preferRight: Bool
    ) -> SignalAvailability<T> {
        switch (lhs, rhs) {
        case (.known, .unknown): return lhs
        case (.unknown, .known): return rhs
        case (.known, .known), (.unknown, .unknown):
            return preferRight ? rhs : lhs
        }
    }

    /// Newest copy wins; on equal dates prefer the richer copy, then a stable order so merging stays commutative.
    private func mergeWorkflow(
        _ lhs: WorkflowMetadata?,
        lhsDate: Date,
        _ rhs: WorkflowMetadata?,
        rhsDate: Date
    ) -> WorkflowMetadata? {
        guard let l = lhs else { return rhs }
        guard let r = rhs else { return l }
        if lhsDate != rhsDate {
            return rhsDate > lhsDate ? r : l
        }
        let lRichness = (l.projectStatuses.count, l.labels.count)
        let rRichness = (r.projectStatuses.count, r.labels.count)
        if lRichness != rRichness {
            return lRichness > rRichness ? l : r
        }
        let lKey = (l.projectStatuses + ["|"] + l.labels).joined(separator: ",")
        let rKey = (r.projectStatuses + ["|"] + r.labels).joined(separator: ",")
        return lKey <= rKey ? l : r
    }

    private func mergeIssueMetadata(
        _ lhs: IssueMetadata?,
        lhsDate: Date,
        _ rhs: IssueMetadata?,
        rhsDate: Date
    ) -> IssueMetadata? {
        switch (lhs, rhs) {
        case (nil, nil):
            return nil
        case (let l?, nil):
            return l
        case (nil, let r?):
            return r
        case (let l?, let r?):
            if lhsDate != rhsDate {
                return rhsDate > lhsDate ? r : l
            }
            let lRichness = (l.ancestorIssueIDs.count, l.issueType != nil ? 1 : 0, l.labels.count)
            let rRichness = (r.ancestorIssueIDs.count, r.issueType != nil ? 1 : 0, r.labels.count)
            if lRichness != rRichness {
                return lRichness > rRichness ? l : r
            }
            let lKey = "\(l.openBlockerCount)|" + (l.issueType ?? "") + "|" + l.labels.joined(separator: ",")
            let rKey = "\(r.openBlockerCount)|" + (r.issueType ?? "") + "|" + r.labels.joined(separator: ",")
            return lKey <= rKey ? l : r
        }
    }

    private func pickHigherPriorityCopilotState(
        _ lhs: CopilotSessionState?,
        _ rhs: CopilotSessionState?
    ) -> CopilotSessionState? {
        switch (lhs, rhs) {
        case (nil, nil): return nil
        case (let l?, nil): return l
        case (nil, let r?): return r
        case (let l?, let r?):
            return copilotPriority(l) >= copilotPriority(r) ? l : r
        }
    }

    private func copilotPriority(_ state: CopilotSessionState) -> Int {
        switch state {
        case .waitingForUser: 9
        case .failed: 8
        case .timedOut: 7
        case .completed: 6
        case .inProgress: 5
        case .queued: 4
        case .idle: 3
        case .cancelled: 2
        case .unknown: 1
        }
    }
}
