import Domain
import Foundation
import Testing

@Suite("RuleBasedPrioritizer Golden Matrix Tests")
struct RuleBasedPrioritizerTests {
    private let prioritizer = RuleBasedPrioritizer()
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let personalScope = WorkspaceScope.personal(ownerLogin: "abraham")

    private func context(
        scope: WorkspaceScope? = nil,
        snoozed: Set<TaskCanonicalID> = [],
        skipped: Set<TaskCanonicalID> = []
    ) -> RankingContext {
        RankingContext(
            currentUserLogin: "abraham",
            scope: scope ?? personalScope,
            now: now,
            snoozedIDs: snoozed,
            skippedIDs: skipped
        )
    }

    private func makePR(
        number: Int,
        owner: String = "abraham",
        author: String = "abraham",
        isAuthorBot: Bool = false,
        sources: Set<TaskSource> = [.authoredPR],
        isOpen: Bool = true,
        updatedOffset: TimeInterval = -600,
        lastActivityByCurrentUser: Bool = false,
        isDraft: Bool = false,
        mergeable: SignalAvailability<MergeableState> = .known(.clean),
        checks: SignalAvailability<ChecksRollup> = .known(.passing),
        reviewDecision: SignalAvailability<ReviewDecision> = .unknown(reason: "none"),
        additions: Int? = 200,
        deletions: Int? = 50,
        workflowsAwaitingApprovalCount: Int = 0,
        workflow: WorkflowMetadata? = nil,
        copilotState: CopilotSessionState? = nil,
        notificationThreadID: String? = nil,
        snoozeExpiredAt: Date? = nil
    ) -> TaskItem {
        TaskItem(
            canonicalID: TaskCanonicalID("pr:\(owner.lowercased())/right-meow#\(number)"),
            repoOwner: owner,
            repoName: "right-meow",
            kind: .pullRequest,
            number: number,
            title: "PR #\(number)",
            url: URL(string: "https://github.com/\(owner)/right-meow/pull/\(number)")!,
            authorLogin: author,
            isAuthorBot: isAuthorBot,
            sources: sources,
            isOpen: isOpen,
            updatedAt: now.addingTimeInterval(updatedOffset),
            lastHumanActivityAt: now.addingTimeInterval(updatedOffset),
            lastActivityByCurrentUser: lastActivityByCurrentUser,
            prHealth: PRHealth(
                isDraft: isDraft,
                mergeableState: mergeable,
                checksState: checks,
                reviewDecision: reviewDecision,
                hasUnresolvedReviewThreads: .known(false),
                additions: additions,
                deletions: deletions,
                workflowsAwaitingApprovalCount: workflowsAwaitingApprovalCount
            ),
            workflow: workflow,
            copilotState: copilotState,
            linkedPRNumber: copilotState != nil ? number : nil,
            notificationThreadID: notificationThreadID,
            snoozeExpiredAt: snoozeExpiredAt
        )
    }

    private func makeIssue(
        number: Int,
        owner: String = "abraham",
        repo: String = "right-meow",
        author: String = "sara",
        sources: Set<TaskSource> = [.assignedIssue],
        isOpen: Bool = true,
        updatedOffset: TimeInterval = -600,
        lastActivityByCurrentUser: Bool = false,
        issueMetadata: IssueMetadata? = nil,
        workflow: WorkflowMetadata? = nil,
        notificationThreadID: String? = nil,
        snoozeExpiredAt: Date? = nil
    ) -> TaskItem {
        TaskItem(
            canonicalID: TaskCanonicalID("issue:\(owner.lowercased())/\(repo.lowercased())#\(number)"),
            repoOwner: owner,
            repoName: repo,
            kind: .issue,
            number: number,
            title: "Issue #\(number)",
            url: URL(string: "https://github.com/\(owner)/\(repo)/issues/\(number)")!,
            authorLogin: author,
            sources: sources,
            isOpen: isOpen,
            updatedAt: now.addingTimeInterval(updatedOffset),
            lastHumanActivityAt: now.addingTimeInterval(updatedOffset),
            lastActivityByCurrentUser: lastActivityByCurrentUser,
            issueMetadata: issueMetadata,
            workflow: workflow,
            notificationThreadID: notificationThreadID,
            snoozeExpiredAt: snoozeExpiredAt
        )
    }

    @Test(
        "Baseline priority hierarchy orders Copilot waiting > merge conflict > CI failing > changes requested > direct review > mention > ready to merge > assigned issue > team review > subscribed notification"
    )
    func fullPriorityOrderingHierarchy() async {
        let copilotWaiting = TaskItem(
            canonicalID: TaskCanonicalID("copilot:wait-1"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .copilotSession,
            title: "Waiting session",
            url: URL(string: "https://github.com/abraham/right-meow/copilot/tasks/wait-1")!,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.copilotAgentTask(taskID: "wait-1")],
            updatedAt: now.addingTimeInterval(-600),
            lastHumanActivityAt: now.addingTimeInterval(-600),
            copilotState: .waitingForUser
        )
        let mergeConflict = makePR(number: 1, mergeable: .known(.conflicting))
        let ciFailing = makePR(number: 2, checks: .known(.failing(count: 2)))
        let changesRequested = makePR(number: 3, reviewDecision: .known(.changesRequested))
        let directReview = makePR(number: 4, author: "sara", sources: [.reviewRequestedDirectly])
        let directMention = makeIssue(number: 5, sources: [.directMention])
        let readyToMerge = makePR(number: 6, reviewDecision: .known(.approved))
        let assignedIssue = makeIssue(number: 7, sources: [.assignedIssue])
        let teamReview = makePR(number: 8, author: "sara", sources: [.reviewRequestedViaTeam(teamSlug: "core")])
        let passiveNotif = TaskItem(
            canonicalID: TaskCanonicalID("notif:sub-1"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .notificationOnly,
            title: "Discussion update",
            url: URL(string: "https://github.com/abraham/right-meow")!,
            authorLogin: "sara",
            sources: [.unreadNotification(reason: .subscribed)],
            updatedAt: now.addingTimeInterval(-600),
            lastHumanActivityAt: now.addingTimeInterval(-600),
            notificationThreadID: "sub-1"
        )

        let items = [
            passiveNotif, teamReview, assignedIssue, readyToMerge, directMention,
            directReview, changesRequested, ciFailing, mergeConflict, copilotWaiting,
        ]
        let ranked = await Task.detached {
            self.prioritizer.rank(items: items, context: self.context(), policy: .balanced)
        }.value

        #expect(
            ranked.map(\.id.rawValue) == [
                "copilot:wait-1",
                "pr:abraham/right-meow#1",
                "pr:abraham/right-meow#2",
                "pr:abraham/right-meow#3",
                "pr:abraham/right-meow#4",
                "issue:abraham/right-meow#5",
                "pr:abraham/right-meow#6",
                "issue:abraham/right-meow#7",
                "pr:abraham/right-meow#8",
                "notif:sub-1",
            ])
        #expect(ranked[0].reasons.first?.badgeText == "Copilot waiting for you")
        #expect(ranked[1].reasons.first?.badgeText == "Merge conflict")
        #expect(ranked[2].reasons.first?.badgeText == "2 checks failing")
        #expect(ranked[6].reasons.first?.badgeText == "Ready to merge")
    }

    @Test(
        "Max-primary + bounded secondary cap prevents minor signal stacking from beating a critical blocker while multi-blocker beats single-blocker"
    )
    func boundedSecondaryAccumulation() async {
        let multiBlocker = makePR(
            number: 10,
            sources: [.authoredPR, .directMention],
            mergeable: .known(.conflicting),
            checks: .known(.failing(count: 2)),
            reviewDecision: .known(.changesRequested)
        )
        let singleConflict = makePR(number: 11, mergeable: .known(.conflicting))
        let minorStack = makeIssue(
            number: 12,
            sources: [.assignedIssue, .unreadNotification(reason: .author)],
            notificationThreadID: "t-12"
        )

        let ranked = await Task.detached {
            self.prioritizer.rank(
                items: [minorStack, singleConflict, multiBlocker], context: self.context(), policy: .balanced)
        }.value

        #expect(
            ranked.map(\.id.rawValue) == [
                "pr:abraham/right-meow#10",
                "pr:abraham/right-meow#11",
                "issue:abraham/right-meow#12",
            ])
        // Secondary sum on #10 (85*0.35 + 80*0.35 + 65*0.35 = 80.5) must be clamped to 35!
        // Total: 90 (primary) + 35 (cap) + 6 (multi-source) + 15 (freshness) = 146.
        #expect(abs(ranked[0].finalScore - 146.0) < 0.01)
    }

    @Test(
        "Modifiers apply draft dampener, bot dampener (excluding Copilot), self-last-actor dampener, review-failing-CI dampener, small-PR quick win, and snooze wake bump"
    )
    func modifiersAndDampeners() async {
        let smallCleanReview = makePR(
            number: 1, author: "sara", sources: [.reviewRequestedDirectly], additions: 40, deletions: 20)
        let largeCleanReview = makePR(
            number: 2, author: "sara", sources: [.reviewRequestedDirectly], additions: 400, deletions: 100)
        let brokenAuthorReview = makePR(
            number: 3, author: "sara", sources: [.reviewRequestedDirectly], checks: .known(.failing(count: 1)))
        let draftPR = makePR(number: 4, isDraft: true, mergeable: .known(.conflicting))
        let dependabotPR = makePR(
            number: 5, author: "dependabot[bot]", isAuthorBot: true, sources: [.reviewRequestedDirectly])
        let waitingOnReplyIssue = makeIssue(number: 6, lastActivityByCurrentUser: true)
        let wokenSnoozeIssue = makeIssue(number: 7, snoozeExpiredAt: now.addingTimeInterval(-300))
        let regularIssue = makeIssue(number: 8)

        let ranked = await Task.detached {
            self.prioritizer.rank(
                items: [
                    regularIssue, wokenSnoozeIssue, waitingOnReplyIssue, dependabotPR, draftPR, brokenAuthorReview,
                    largeCleanReview, smallCleanReview,
                ],
                context: self.context(),
                policy: .balanced
            )
        }.value

        let rankIndex: [String: Int] = Dictionary(
            uniqueKeysWithValues: ranked.enumerated().map { ($0.element.id.rawValue, $0.offset) })
        // Small PR (+8) beats large PR
        #expect(rankIndex["pr:abraham/right-meow#1"]! < rankIndex["pr:abraham/right-meow#2"]!)
        // Clean review beats review on author's failing CI (-15)
        #expect(rankIndex["pr:abraham/right-meow#2"]! < rankIndex["pr:abraham/right-meow#3"]!)
        // Clean human review beats Dependabot review (-20)
        #expect(rankIndex["pr:abraham/right-meow#2"]! < rankIndex["pr:abraham/right-meow#5"]!)
        // Woken snooze (+15) beats regular issue
        #expect(rankIndex["issue:abraham/right-meow#7"]! < rankIndex["issue:abraham/right-meow#8"]!)
        // Regular issue beats waiting-on-reply (-25)
        #expect(rankIndex["issue:abraham/right-meow#8"]! < rankIndex["issue:abraham/right-meow#6"]!)
        // Draft PR dampened (-35) drops below clean review
        #expect(rankIndex["pr:abraham/right-meow#2"]! < rankIndex["pr:abraham/right-meow#4"]!)
    }

    @Test("Time dynamics boost overdue reviews, decay stale assigned issues and old subscribed notifications")
    func timeDynamicsAndAntiStarvation() async {
        // 5-day-old direct review request gets +9 anti-starvation boost vs 2-day-old direct review (+2 freshness)
        let overdueReview = makePR(
            number: 1, author: "sara", sources: [.reviewRequestedDirectly], updatedOffset: -5 * 86_400)
        let twoDayReview = makePR(
            number: 2, author: "sara", sources: [.reviewRequestedDirectly], updatedOffset: -2 * 86_400)

        let staleIssue = makeIssue(number: 3, updatedOffset: -20 * 86_400)
        let recentIssue = makeIssue(number: 4, updatedOffset: -1800)

        let oldSubNotif = TaskItem(
            canonicalID: TaskCanonicalID("notif:old"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .notificationOnly,
            title: "Old thread",
            url: URL(string: "https://github.com/abraham/right-meow")!,
            authorLogin: "sara",
            sources: [.unreadNotification(reason: .subscribed)],
            updatedAt: now.addingTimeInterval(-10 * 86_400),
            lastHumanActivityAt: now.addingTimeInterval(-10 * 86_400),
            notificationThreadID: "old"
        )

        let ranked = await Task.detached {
            self.prioritizer.rank(
                items: [oldSubNotif, staleIssue, twoDayReview, overdueReview, recentIssue],
                context: self.context(),
                policy: .balanced
            )
        }.value

        let idx = Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($0.element.id.rawValue, $0.offset) })
        #expect(idx["pr:abraham/right-meow#1"]! < idx["pr:abraham/right-meow#2"]!)
        #expect(idx["issue:abraham/right-meow#4"]! < idx["issue:abraham/right-meow#3"]!)
        // Old passive notification decays down to 15 - 15 = 0.
        let notifScore = ranked.first { $0.id.rawValue == "notif:old" }?.finalScore ?? 999
        #expect(abs(notifScore - 0.0) < 0.01)
    }

    @Test(
        "Partial unknown PR health never falsely triggers merge conflict or failing CI; non-actionable Copilot states and closed items without notifications are filtered"
    )
    func partialDataAndActionabilityGate() async {
        let unknownPR = makePR(
            number: 1,
            mergeable: .unknown(reason: "computing"),
            checks: .unknown(reason: "rate_limited"),
            reviewDecision: .unknown(reason: "none")
        )
        let queuedCopilot = TaskItem(
            canonicalID: TaskCanonicalID("copilot:q1"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .copilotSession,
            title: "Running",
            url: URL(string: "https://github.com/abraham/right-meow/copilot/tasks/q1")!,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.copilotAgentTask(taskID: "q1")],
            updatedAt: now,
            copilotState: .inProgress
        )
        let closedSilent = makeIssue(number: 2, isOpen: false, notificationThreadID: nil)
        let closedUnread = makeIssue(
            number: 3,
            sources: [.unreadNotification(reason: .mention)],
            isOpen: false,
            notificationThreadID: "t-closed"
        )
        let wrongOrg = makeIssue(number: 4, owner: "acme-org")

        let ranked = await Task.detached {
            self.prioritizer.rank(
                items: [unknownPR, queuedCopilot, closedSilent, closedUnread, wrongOrg],
                context: self.context(),
                policy: .balanced
            )
        }.value

        let ids = Set(ranked.map(\.id.rawValue))
        #expect(ids == ["pr:abraham/right-meow#1", "issue:abraham/right-meow#3"])
        let pr1 = ranked.first { $0.id.rawValue == "pr:abraham/right-meow#1" }
        #expect(pr1?.components.contains { $0.signalID == .prAuthoredMergeConflict } == false)
        #expect(pr1?.components.contains { $0.signalID == .prAuthoredCIFailing } == false)
    }

    @Test("Presets shift ranking cleanly and 100 repeated runs produce byte-identical deterministic order")
    func presetsAndDeterminism() async {
        let review = makePR(number: 1, author: "sara", sources: [.reviewRequestedDirectly])
        let changesReq = makePR(number: 2, reviewDecision: .known(.changesRequested))

        // Default Balanced: changesRequested (80) > directReview (75)
        let balanced = await Task.detached {
            self.prioritizer.rank(items: [review, changesReq], context: self.context(), policy: .balanced)
        }.value
        #expect(balanced.first?.id.rawValue == "pr:abraham/right-meow#2")

        // Unblock Team: directReview (75 + 15 = 90) > changesRequested (80)
        var unblockPolicy = RankingPolicy.balanced
        unblockPolicy.preset = .unblockTeam
        let unblock = await Task.detached {
            self.prioritizer.rank(items: [review, changesReq], context: self.context(), policy: unblockPolicy)
        }.value
        #expect(unblock.first?.id.rawValue == "pr:abraham/right-meow#1")

        // Determinism across 100 runs with tied items
        let tieA = makePR(
            number: 20, author: "sara", sources: [.reviewRequestedDirectly], additions: 100, deletions: 100)
        let tieB = makePR(number: 21, author: "sara", sources: [.reviewRequestedDirectly], additions: 80, deletions: 80)
        let baselineOrder = await Task.detached {
            self.prioritizer.rank(items: [tieA, tieB], context: self.context(), policy: .balanced).map(\.id)
        }.value
        // Smaller diff (160 < 200) breaks tie cleanly in favor of #21!
        #expect(baselineOrder.first == TaskCanonicalID("pr:abraham/right-meow#21"))

        for _ in 0..<100 {
            let order = await Task.detached {
                self.prioritizer.rank(items: [tieB, tieA], context: self.context(), policy: .balanced).map(\.id)
            }.value
            #expect(order == baselineOrder)
        }
    }

    @Test("Tie-breaker cascade falls back cleanly to canonicalID when score, diff, and timestamps match")
    func tieBreakerCanonicalIDFallback() async {
        let issue10 = makeIssue(number: 10, updatedOffset: -600)
        let issue02 = makeIssue(number: 2, updatedOffset: -600)
        let issue99 = makeIssue(number: 99, updatedOffset: -600)

        let forward = await Task.detached {
            self.prioritizer.rank(items: [issue99, issue10, issue02], context: self.context(), policy: .balanced).map(
                \.id.rawValue)
        }.value
        let reversed = await Task.detached {
            self.prioritizer.rank(items: [issue02, issue10, issue99], context: self.context(), policy: .balanced).map(
                \.id.rawValue)
        }.value

        #expect(forward == reversed)
        #expect(
            forward == [
                "issue:abraham/right-meow#10",
                "issue:abraham/right-meow#2",
                "issue:abraham/right-meow#99",
            ])
    }

    @Test(
        "Sub-issues of an assigned epic (by label or issue type, direct or nested) receive +10 boost and Epic sub-issue reason without overtaking ready-to-merge PRs or mentions"
    )
    func epicSubIssuePriorityBoostAndOrdering() async {
        let labelEpic = makeIssue(
            number: 100,
            issueMetadata: IssueMetadata(labels: ["Epic", "roadmap"])
        )
        let typeEpic = makeIssue(
            number: 200,
            repo: "roadmap",
            issueMetadata: IssueMetadata(issueType: "epic")
        )
        let directChild = makeIssue(
            number: 101,
            issueMetadata: IssueMetadata(ancestorIssueIDs: [labelEpic.canonicalID])
        )
        // Grandchild whose intermediate parent (#201) is not in the queue, using full GraphQL ancestor chain.
        let nestedGrandchild = makeIssue(
            number: 202,
            issueMetadata: IssueMetadata(
                ancestorIssueIDs: [
                    TaskCanonicalID("issue:abraham/roadmap#201"),
                    typeEpic.canonicalID,
                ]
            )
        )
        // Transitive grandchild whose direct parent (#101) is in the queue and points to #100.
        let transitiveGrandchild = makeIssue(
            number: 102,
            issueMetadata: IssueMetadata(ancestorIssueIDs: [directChild.canonicalID])
        )
        let regularIssue = makeIssue(number: 300)
        let readyToMergePR = makePR(number: 400, reviewDecision: .known(.approved))
        let directMention = makeIssue(number: 500, sources: [.directMention])

        let ranked = await Task.detached {
            self.prioritizer.rank(
                items: [
                    regularIssue, labelEpic, typeEpic, directChild, nestedGrandchild,
                    transitiveGrandchild, readyToMergePR, directMention,
                ],
                context: self.context(),
                policy: .balanced
            )
        }.value

        let scoreByID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.id, $0) })
        let regularScore = scoreByID[regularIssue.canonicalID]!.finalScore

        for boosted in [directChild, nestedGrandchild, transitiveGrandchild] {
            let entry = try! #require(scoreByID[boosted.canonicalID])
            #expect(abs(entry.finalScore - (regularScore + 10.0)) < 0.01)
            #expect(entry.components.contains { $0.signalID == .modEpicSubIssue && abs($0.delta - 10.0) < 0.01 })
            #expect(entry.reasons.contains { $0.signalID == .modEpicSubIssue && $0.badgeText == "Epic sub-issue" })
        }

        // Epics themselves are NOT boosted by themselves.
        #expect(abs(scoreByID[labelEpic.canonicalID]!.finalScore - regularScore) < 0.01)
        #expect(scoreByID[labelEpic.canonicalID]!.components.contains { $0.signalID == .modEpicSubIssue } == false)

        // Ordering: directMention (65) > readyToMergePR (62) > epic sub-issues (60) > regular issue (50).
        let rankIndex = Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($0.element.id, $0.offset) })
        #expect(rankIndex[directMention.canonicalID]! < rankIndex[readyToMergePR.canonicalID]!)
        #expect(rankIndex[readyToMergePR.canonicalID]! < rankIndex[directChild.canonicalID]!)
        #expect(rankIndex[directChild.canonicalID]! < rankIndex[regularIssue.canonicalID]!)
        #expect(rankIndex[nestedGrandchild.canonicalID]! < rankIndex[regularIssue.canonicalID]!)
        #expect(rankIndex[transitiveGrandchild.canonicalID]! < rankIndex[regularIssue.canonicalID]!)
    }

    @Test(
        "Epic sub-issue boost still applies when the epic is snoozed or skipped, does not stack across nested epics, and ignores unassigned, closed, non-epic, or cyclic parents"
    )
    func epicSubIssueEdgeCases() async {
        // Snoozed assigned epic still boosts its sub-issue.
        let snoozedEpic = makeIssue(number: 1, issueMetadata: IssueMetadata(labels: ["epic"]))
        let childOfSnoozedEpic = makeIssue(
            number: 2,
            issueMetadata: IssueMetadata(ancestorIssueIDs: [snoozedEpic.canonicalID])
        )
        // Nested sub-epic under assigned epic -> child gets +10 once, not +20.
        let subEpic = makeIssue(
            number: 3,
            issueMetadata: IssueMetadata(issueType: "Epic", ancestorIssueIDs: [snoozedEpic.canonicalID])
        )
        let childOfSubEpic = makeIssue(
            number: 4,
            issueMetadata: IssueMetadata(ancestorIssueIDs: [subEpic.canonicalID, snoozedEpic.canonicalID])
        )
        // Unassigned epic (only mentioned) must NOT boost its sub-issue.
        let mentionedOnlyEpic = makeIssue(
            number: 10,
            sources: [.directMention],
            issueMetadata: IssueMetadata(labels: ["epic"])
        )
        let childOfMentionedEpic = makeIssue(
            number: 11,
            issueMetadata: IssueMetadata(ancestorIssueIDs: [mentionedOnlyEpic.canonicalID])
        )
        // Closed assigned epic must NOT boost its sub-issue.
        let closedEpic = makeIssue(
            number: 20,
            isOpen: false,
            issueMetadata: IssueMetadata(issueType: "epic")
        )
        let childOfClosedEpic = makeIssue(
            number: 21,
            issueMetadata: IssueMetadata(ancestorIssueIDs: [closedEpic.canonicalID])
        )
        // Regular (non-epic) assigned parent must NOT boost its sub-issue.
        let regularParent = makeIssue(
            number: 30,
            issueMetadata: IssueMetadata(labels: ["feature"], issueType: "Task")
        )
        let childOfRegularParent = makeIssue(
            number: 31,
            issueMetadata: IssueMetadata(ancestorIssueIDs: [regularParent.canonicalID])
        )
        // Cyclic parents must terminate safely without boosting.
        let cycleA = makeIssue(
            number: 40,
            issueMetadata: IssueMetadata(ancestorIssueIDs: [TaskCanonicalID("issue:abraham/right-meow#41")])
        )
        let cycleB = makeIssue(
            number: 41,
            issueMetadata: IssueMetadata(ancestorIssueIDs: [TaskCanonicalID("issue:abraham/right-meow#40")])
        )

        let items = [
            snoozedEpic, childOfSnoozedEpic, subEpic, childOfSubEpic,
            mentionedOnlyEpic, childOfMentionedEpic, closedEpic, childOfClosedEpic,
            regularParent, childOfRegularParent, cycleA, cycleB,
        ]
        let ranked = await Task.detached {
            self.prioritizer.rank(
                items: items,
                context: self.context(snoozed: [snoozedEpic.canonicalID]),
                policy: .balanced
            )
        }.value

        let byID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.id, $0) })
        // Snoozed epic is filtered from queue, yet its descendants are boosted once (+10).
        #expect(byID[snoozedEpic.canonicalID] == nil)
        #expect(
            byID[childOfSnoozedEpic.canonicalID]?.components.filter { $0.signalID == .modEpicSubIssue }.count == 1)
        #expect(byID[subEpic.canonicalID]?.components.filter { $0.signalID == .modEpicSubIssue }.count == 1)
        #expect(byID[childOfSubEpic.canonicalID]?.components.filter { $0.signalID == .modEpicSubIssue }.count == 1)

        // Non-qualifying cases must NOT receive the boost.
        for unboosted in [childOfMentionedEpic, childOfClosedEpic, childOfRegularParent, cycleA, cycleB] {
            #expect(byID[unboosted.canonicalID]?.components.contains { $0.signalID == .modEpicSubIssue } == false)
        }
    }

    @Test(
        "Owned repository issues and PRs rank cleanly below assigned items, never inflate multi-source bonus on assigned items, and still apply draft/bot dampeners"
    )
    func ownedRepositoryItemsRanking() async {
        let assignedOnly = makeIssue(number: 1, sources: [.assignedIssue])
        let assignedPlusOwned = makeIssue(number: 2, sources: [.assignedIssue, .ownedRepository])
        let openRepoPR = makePR(number: 3, author: "sara", sources: [.ownedRepository])
        let openRepoIssue = makeIssue(number: 4, author: "sara", sources: [.ownedRepository])
        let botRepoPR = makePR(number: 5, author: "dependabot[bot]", isAuthorBot: true, sources: [.ownedRepository])
        let subscribedNotif = TaskItem(
            canonicalID: TaskCanonicalID("notif:sub-owned"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .notificationOnly,
            title: "Discussion",
            url: URL(string: "https://github.com/abraham/right-meow")!,
            authorLogin: "sara",
            sources: [.unreadNotification(reason: .subscribed)],
            updatedAt: now.addingTimeInterval(-600),
            lastHumanActivityAt: now.addingTimeInterval(-600),
            notificationThreadID: "sub-owned"
        )

        let ranked = await Task.detached {
            self.prioritizer.rank(
                items: [subscribedNotif, botRepoPR, openRepoIssue, openRepoPR, assignedPlusOwned, assignedOnly],
                context: self.context(),
                policy: .balanced
            )
        }.value

        let byID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.id, $0) })

        // .ownedRepository must NOT inflate an already-assigned issue's score or add mod.multi_source.
        #expect(
            abs(byID[assignedOnly.canonicalID]!.finalScore - byID[assignedPlusOwned.canonicalID]!.finalScore) < 0.01)
        #expect(byID[assignedPlusOwned.canonicalID]!.components.contains { $0.signalID == .modMultiSource } == false)
        #expect(byID[assignedPlusOwned.canonicalID]!.components.contains { $0.signalID == .repoOpenIssue } == false)

        // Ordering: assigned issue (50) > open repo PR (40) > open repo issue (30) > bot repo PR (40-20=20) > subscribed notif (15)
        let idx = Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($0.element.id, $0.offset) })
        #expect(idx[assignedPlusOwned.canonicalID]! < idx[openRepoPR.canonicalID]!)
        #expect(idx[openRepoPR.canonicalID]! < idx[openRepoIssue.canonicalID]!)
        #expect(idx[openRepoIssue.canonicalID]! < idx[botRepoPR.canonicalID]!)
        #expect(idx[botRepoPR.canonicalID]! < idx[subscribedNotif.canonicalID]!)

        #expect(byID[openRepoPR.canonicalID]?.reasons.first?.badgeText == "Open PR")
        #expect(byID[openRepoIssue.canonicalID]?.reasons.first?.badgeText == "Open issue")
    }

    @Test("Kanban labels and project columns like Backlog, Icebox, and On hold dampen a task by 30")
    func parkedWorkIsDampened() async {
        let active = makeIssue(number: 1)
        let backlogLabel = makeIssue(number: 2, workflow: WorkflowMetadata(labels: ["bug", "status: Backlog"]))
        let iceboxColumn = makeIssue(
            number: 3, workflow: WorkflowMetadata(labels: ["later"], projectStatuses: ["🧊 Icebox"]))
        let onHold = makeIssue(number: 4, workflow: WorkflowMetadata(labels: ["On-Hold"]))
        let lookalikes = makeIssue(
            number: 5,
            workflow: WorkflowMetadata(labels: ["backlog-cleanup", "Translater"], projectStatuses: ["Ready"]))

        let ranked = await Task.detached {
            self.prioritizer.rank(
                items: [backlogLabel, iceboxColumn, onHold, lookalikes, active],
                context: self.context(),
                policy: .balanced
            )
        }.value
        let byID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.id, $0) })
        func parked(_ item: TaskItem) -> ScoreComponent? {
            byID[item.canonicalID]?.components.first { $0.signalID == .modParked }
        }

        #expect(parked(active) == nil)
        #expect(parked(lookalikes) == nil)
        #expect(parked(backlogLabel)?.explanation == "Parked: status: Backlog")
        #expect(parked(iceboxColumn)?.explanation == "Parked: 🧊 Icebox")
        #expect(parked(onHold)?.delta == -30)
        #expect(abs(byID[active.canonicalID]!.finalScore - byID[backlogLabel.canonicalID]!.finalScore - 30) < 0.01)
        #expect(Set(ranked.prefix(2).map(\.id)) == [active.canonicalID, lookalikes.canonicalID])
    }

    @Test("Open blocked-by issues and blocked labels or project columns dampen a task by 30")
    func blockedWorkIsDampened() async {
        let active = makeIssue(number: 1, workflow: WorkflowMetadata(labels: ["unblocked"]))
        let blockedByIssues = makeIssue(number: 2, issueMetadata: IssueMetadata(openBlockerCount: 2))
        let blockedByOne = makeIssue(number: 3, issueMetadata: IssueMetadata(openBlockerCount: 1))
        let blockedLabel = makeIssue(number: 4, workflow: WorkflowMetadata(labels: ["status: Blocked"]))
        let blockedColumn = makeIssue(number: 5, workflow: WorkflowMetadata(projectStatuses: ["⛔ Blocked"]))

        let ranked = await Task.detached {
            self.prioritizer.rank(
                items: [blockedByIssues, blockedByOne, blockedLabel, blockedColumn, active],
                context: self.context(),
                policy: .balanced
            )
        }.value
        let byID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.id, $0) })
        func blocked(_ item: TaskItem) -> ScoreComponent? {
            byID[item.canonicalID]?.components.first { $0.signalID == .modBlocked }
        }

        #expect(blocked(active) == nil)
        #expect(blocked(blockedByIssues)?.explanation == "Blocked by 2 open issues")
        #expect(blocked(blockedByOne)?.explanation == "Blocked by 1 open issue")
        #expect(blocked(blockedLabel)?.explanation == "Blocked: status: Blocked")
        #expect(blocked(blockedColumn)?.delta == -30)
        #expect(abs(byID[active.canonicalID]!.finalScore - byID[blockedLabel.canonicalID]!.finalScore - 30) < 0.01)
        #expect(ranked.first?.id == active.canonicalID)
    }

    @Test(
        "PRs with workflows awaiting approval rank above CI failing and direct reviews, even for Copilot drafts or new contributors"
    )
    func workflowsAwaitingApprovalRanksHigh() async {
        let mergeConflict = makePR(number: 1, mergeable: .known(.conflicting))
        let copilotDraftPendingCI = makePR(
            number: 2,
            author: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.ownedRepository],
            isDraft: true,
            checks: .unknown(reason: "no_checks"),
            workflowsAwaitingApprovalCount: 2
        )
        let contributorPendingCI = makePR(
            number: 3,
            author: "new-contributor",
            sources: [.ownedRepository],
            checks: .unknown(reason: "no_checks"),
            workflowsAwaitingApprovalCount: 1
        )
        let ciFailing = makePR(number: 4, checks: .known(.failing(count: 1)))
        let directReview = makePR(number: 5, author: "sara", sources: [.reviewRequestedDirectly])

        let policyWithoutDrafts = RankingPolicy(
            preset: .balanced,
            prioritizePRBlockers: true,
            prioritizeCopilotSessions: true,
            boostMentionsAndReviews: true,
            includeDraftPRs: false
        )

        let ranked = await Task.detached {
            self.prioritizer.rank(
                items: [directReview, ciFailing, contributorPendingCI, copilotDraftPendingCI, mergeConflict],
                context: self.context(),
                policy: policyWithoutDrafts
            )
        }.value

        let byID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.id, $0) })
        let idx = Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($0.element.id, $0.offset) })

        // Draft Copilot PR awaiting workflow approval is NOT dropped by includeDraftPRs == false,
        // nor penalized by mod.draft_pr or mod.bot_author.
        #expect(byID[copilotDraftPendingCI.canonicalID] != nil)
        #expect(
            byID[copilotDraftPendingCI.canonicalID]!.components.contains { $0.signalID == .modDraftPR } == false
        )
        #expect(
            byID[copilotDraftPendingCI.canonicalID]!.components.contains { $0.signalID == .modBotAuthor } == false
        )
        #expect(byID[copilotDraftPendingCI.canonicalID]?.reasons.first?.badgeText == "2 workflows awaiting approval")
        #expect(byID[contributorPendingCI.canonicalID]?.reasons.first?.badgeText == "1 workflow awaiting approval")
        #expect(byID[contributorPendingCI.canonicalID]?.reasons.first?.severity == .critical)

        // Ordering: merge conflict (90) > workflow approvals (88) > CI failing (85) > direct review (75)
        #expect(idx[mergeConflict.canonicalID]! < idx[contributorPendingCI.canonicalID]!)
        #expect(idx[contributorPendingCI.canonicalID]! < idx[ciFailing.canonicalID]!)
        #expect(idx[copilotDraftPendingCI.canonicalID]! < idx[ciFailing.canonicalID]!)
        #expect(idx[ciFailing.canonicalID]! < idx[directReview.canonicalID]!)
    }

    @Test("Security and bounty labels or project columns uprank issues and PRs by 25 without matching substrings")
    func securityAndBountyWorkIsUpranked() async {
        let regularIssue = makeIssue(number: 1, workflow: WorkflowMetadata(labels: ["bug"]))
        let securityLabel = makeIssue(number: 2, workflow: WorkflowMetadata(labels: ["area: Security"]))
        let bountyColumn = makeIssue(number: 3, workflow: WorkflowMetadata(projectStatuses: ["💰 Bug Bounty"]))
        let bothMarkers = makeIssue(
            number: 4,
            workflow: WorkflowMetadata(labels: ["security"], projectStatuses: ["Bounty"])
        )
        let lookalikes = makeIssue(
            number: 5,
            workflow: WorkflowMetadata(labels: ["insecurity", "bountiful"], projectStatuses: ["Ready"])
        )
        let regularPR = makePR(number: 6, author: "sara", sources: [.reviewRequestedDirectly])
        let securityPR = makePR(
            number: 7,
            author: "sara",
            sources: [.reviewRequestedDirectly],
            workflow: WorkflowMetadata(labels: ["🔒 Security"])
        )

        let ranked = await Task.detached {
            self.prioritizer.rank(
                items: [regularIssue, lookalikes, securityLabel, bountyColumn, bothMarkers, regularPR, securityPR],
                context: self.context(),
                policy: .balanced
            )
        }.value
        let byID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.id, $0) })
        func boost(_ item: TaskItem) -> ScoreComponent? {
            byID[item.canonicalID]?.components.first { $0.signalID == .modSecurityOrBounty }
        }

        #expect(boost(regularIssue) == nil)
        #expect(boost(lookalikes) == nil)
        #expect(boost(regularPR) == nil)

        #expect(boost(securityLabel)?.delta == 25)
        #expect(boost(securityLabel)?.explanation == "Security: area: Security")
        #expect(byID[securityLabel.canonicalID]?.reasons.contains { $0.badgeText == "Security" } == true)

        #expect(boost(bountyColumn)?.delta == 25)
        #expect(boost(bountyColumn)?.explanation == "Bounty: 💰 Bug Bounty")
        #expect(byID[bountyColumn.canonicalID]?.reasons.contains { $0.badgeText == "Bounty" } == true)

        // Both security and bounty apply +25 once (no double-stacking).
        #expect(boost(bothMarkers)?.delta == 25)
        #expect(byID[bothMarkers.canonicalID]?.reasons.contains { $0.badgeText == "Security & bounty" } == true)

        #expect(
            abs(byID[securityLabel.canonicalID]!.finalScore - byID[regularIssue.canonicalID]!.finalScore - 25) < 0.01)
        #expect(abs(byID[securityPR.canonicalID]!.finalScore - byID[regularPR.canonicalID]!.finalScore - 25) < 0.01)
        #expect(ranked.first?.id == securityPR.canonicalID)
    }

    @Test(
        "Draft PRs with passing CI are upranked so they can be marked ready for review, while pending/conflicting/in-progress Copilot drafts stay dampened"
    )
    func draftPRWithPassingCIIsUpranked() async {
        let readyToMerge = makePR(number: 1, reviewDecision: .known(.approved))
        let passingDraft = makePR(
            number: 2,
            lastActivityByCurrentUser: true,
            isDraft: true,
            checks: .known(.passing)
        )
        let assignedIssue = makeIssue(number: 3)
        let pendingDraft = makePR(number: 4, isDraft: true, checks: .known(.pending))
        let inProgressCopilotDraft = makePR(
            number: 5,
            author: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.ownedRepository],
            isDraft: true,
            checks: .known(.passing),
            copilotState: .inProgress
        )

        let ranked = await Task.detached {
            self.prioritizer.rank(
                items: [pendingDraft, inProgressCopilotDraft, assignedIssue, passingDraft, readyToMerge],
                context: self.context(),
                policy: .balanced
            )
        }.value

        let byID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.id, $0) })
        let idx = Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($0.element.id, $0.offset) })

        // Passing authored draft gets pr.draft.ready_for_review (+58) without mod.draft_pr or mod.self_last_actor.
        #expect(byID[passingDraft.canonicalID]?.reasons.first?.badgeText == "Draft CI passing")
        #expect(byID[passingDraft.canonicalID]?.components.contains { $0.signalID == .modDraftPR } == false)
        #expect(byID[passingDraft.canonicalID]?.components.contains { $0.signalID == .modSelfLastActor } == false)

        // Ordering: ready to merge (62) > draft CI passing (58) > assigned issue (50) > pending/in-progress drafts
        #expect(idx[readyToMerge.canonicalID]! < idx[passingDraft.canonicalID]!)
        #expect(idx[passingDraft.canonicalID]! < idx[assignedIssue.canonicalID]!)
        #expect(idx[assignedIssue.canonicalID]! < idx[pendingDraft.canonicalID]!)
        #expect(idx[assignedIssue.canonicalID]! < idx[inProgressCopilotDraft.canonicalID]!)
        #expect(byID[pendingDraft.canonicalID]?.components.contains { $0.signalID == .modDraftPR } == true)
        #expect(byID[inProgressCopilotDraft.canonicalID]?.components.contains { $0.signalID == .modDraftPR } == true)
    }

    @Test(
        "Unresolved review threads score authored PRs without double-counting changes_requested, and block ready_to_merge"
    )
    func unresolvedReviewThreadsScoreAndGateReadyToMerge() async {
        func makePRWithThreads(
            number: Int,
            reviewDecision: SignalAvailability<ReviewDecision>,
            unresolvedThreads: SignalAvailability<Bool>,
            isDraft: Bool = false
        ) -> TaskItem {
            TaskItem(
                canonicalID: TaskCanonicalID("pr:abraham/right-meow#\(number)"),
                repoOwner: "abraham",
                repoName: "right-meow",
                kind: .pullRequest,
                number: number,
                title: "PR #\(number)",
                url: URL(string: "https://github.com/abraham/right-meow/pull/\(number)")!,
                authorLogin: "abraham",
                sources: [.authoredPR],
                updatedAt: now.addingTimeInterval(-600),
                lastHumanActivityAt: now.addingTimeInterval(-600),
                prHealth: PRHealth(
                    isDraft: isDraft,
                    mergeableState: .known(.clean),
                    checksState: .known(.passing),
                    reviewDecision: reviewDecision,
                    hasUnresolvedReviewThreads: unresolvedThreads
                )
            )
        }

        let unresolvedApproved = makePRWithThreads(
            number: 1, reviewDecision: .known(.approved), unresolvedThreads: .known(true))
        let changesRequestedWithThreads = makePRWithThreads(
            number: 2, reviewDecision: .known(.changesRequested), unresolvedThreads: .known(true))
        let cleanApproved = makePRWithThreads(
            number: 3, reviewDecision: .known(.approved), unresolvedThreads: .known(false))
        let draftWithThreads = makePRWithThreads(
            number: 4, reviewDecision: .unknown(reason: "none"), unresolvedThreads: .known(true), isDraft: true)

        let ranked = await Task.detached {
            self.prioritizer.rank(
                items: [cleanApproved, unresolvedApproved, changesRequestedWithThreads, draftWithThreads],
                context: self.context(),
                policy: .balanced
            )
        }.value
        let byID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.id, $0) })

        // Approved PR with unresolved threads scores pr.authored.unresolved_threads (+72), not ready_to_merge.
        #expect(byID[unresolvedApproved.canonicalID]?.primarySignalID == .prAuthoredUnresolvedThreads)
        #expect(
            byID[unresolvedApproved.canonicalID]?.components.contains { $0.signalID == .prAuthoredReadyToMerge }
                == false)
        #expect(byID[unresolvedApproved.canonicalID]?.reasons.first?.badgeText == "Unresolved comments")

        // Changes requested does not double-count unresolved threads.
        #expect(byID[changesRequestedWithThreads.canonicalID]?.primarySignalID == .prAuthoredChangesRequested)
        #expect(
            byID[changesRequestedWithThreads.canonicalID]?.components.contains {
                $0.signalID == .prAuthoredUnresolvedThreads
            } == false)

        // Clean approved PR gets ready_to_merge (+62), ranked below unresolved threads (+72).
        #expect(byID[cleanApproved.canonicalID]?.primarySignalID == .prAuthoredReadyToMerge)
        #expect(byID[unresolvedApproved.canonicalID]!.finalScore > byID[cleanApproved.canonicalID]!.finalScore)

        // Draft PR with unresolved threads does not claim "Draft CI passing".
        #expect(
            byID[draftWithThreads.canonicalID]?.components.contains { $0.signalID == .prDraftReadyForReview }
                == false)
    }

    @Test(
        "RankingContext.recentlyExpiredSnoozeDates awards mod.snooze_woke within 2h and RankedTask.primarySignalID excludes modifiers"
    )
    func contextSnoozeWakeAndTruePrimarySignalID() async {
        let recentlyWoken = makeIssue(
            number: 1,
            sources: [.unreadNotification(reason: .subscribed)],
            workflow: WorkflowMetadata(labels: ["security"])
        )
        let longExpired = makeIssue(number: 2, sources: [.assignedIssue])
        let quietAuthored = makePR(number: 3)
        let pendingDraft = makePR(number: 4, isDraft: true, checks: .known(.pending))

        let ctx = RankingContext(
            currentUserLogin: "abraham",
            scope: personalScope,
            now: now,
            recentlyExpiredSnoozeDates: [
                recentlyWoken.canonicalID: now.addingTimeInterval(-600),
                longExpired.canonicalID: now.addingTimeInterval(-10_800),
            ]
        )

        let ranked = await Task.detached {
            self.prioritizer.rank(
                items: [recentlyWoken, longExpired, quietAuthored, pendingDraft], context: ctx, policy: .balanced)
        }.value
        let byID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.id, $0) })

        // Recently expired snooze gets +15 via RankingContext and surfaces "Snooze expired"; expired > 2h does not.
        #expect(byID[recentlyWoken.canonicalID]?.components.first { $0.signalID == .modSnoozeWoke }?.delta == 15)
        #expect(byID[recentlyWoken.canonicalID]?.reasons.contains { $0.signalID == .modSnoozeWoke } == true)
        #expect(byID[longExpired.canonicalID]?.components.contains { $0.signalID == .modSnoozeWoke } == false)

        // Security modifier (+25) outranks subscribed notification (+15) in reasons, yet primarySignalID stays the primary signal.
        #expect(byID[recentlyWoken.canonicalID]?.reasons.first?.signalID == .modSecurityOrBounty)
        #expect(byID[recentlyWoken.canonicalID]?.primarySignalID == .notifUnreadSubscribed)

        // Open non-draft authored PR without blockers scores pr.authored.open (+25), while a pending draft has no primary signal.
        #expect(byID[quietAuthored.canonicalID]?.primarySignalID == .prAuthoredOpen)
        #expect(byID[quietAuthored.canonicalID]?.reasons.first?.badgeText == "Authored PR")
        #expect(byID[pendingDraft.canonicalID]?.primarySignalID == nil)
    }

    @Test(
        "ScoreComponents sum to deterministicScore even when secondaryCap triggers, and dampener badges never steal slot #1"
    )
    func componentSumInvariantAndDeclarativeReasonOrder() async {
        // 4 stacked signals exceed secondaryCap (35): conflict (90) + CI (85*0.35) + changes (80*0.35) + mention (65*0.35).
        let overloadedPR = makePR(
            number: 10,
            sources: [.authoredPR, .directMention, .unreadNotification(reason: .comment)],
            mergeable: .known(.conflicting),
            checks: .known(.failing(count: 2)),
            reviewDecision: .known(.changesRequested),
            notificationThreadID: "t-10"
        )
        // Low-priority subscribed notification (+15) that is parked (-30) and blocked (-30):
        // positive signal must remain reasons.first ahead of dampener context badges.
        let parkedBlockedSub = makeIssue(
            number: 11,
            sources: [.unreadNotification(reason: .subscribed)],
            issueMetadata: IssueMetadata(openBlockerCount: 1),
            workflow: WorkflowMetadata(labels: ["Backlog"]),
            notificationThreadID: "t-11"
        )

        let ranked = await Task.detached {
            self.prioritizer.rank(items: [overloadedPR, parkedBlockedSub], context: self.context(), policy: .balanced)
        }.value

        for task in ranked {
            let componentSum = task.components.reduce(0) { $0 + $1.delta }
            #expect(abs(componentSum - task.deterministicScore) < 0.001)
            #expect(abs(componentSum - task.finalScore) < 0.001)
        }

        let byID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.id, $0) })
        let capComponent = byID[overloadedPR.canonicalID]?.components.first { $0.signalID == .secondaryCapAdjustment }
        #expect(capComponent != nil)
        #expect(capComponent!.delta < 0)

        let reasons = byID[parkedBlockedSub.canonicalID]?.reasons ?? []
        #expect(reasons.first?.signalID == .notifUnreadSubscribed)
        #expect(reasons.contains { $0.signalID == .modBlocked && $0.badgeText == "Blocked" })
        #expect(reasons.contains { $0.signalID == .modParked && $0.badgeText == "Parked" })
    }
}
