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
                deletions: deletions
            ),
            copilotState: copilotState,
            linkedPRNumber: copilotState != nil ? number : nil,
            notificationThreadID: notificationThreadID,
            snoozeExpiredAt: snoozeExpiredAt
        )
    }

    private func makeIssue(
        number: Int,
        owner: String = "abraham",
        author: String = "sara",
        sources: Set<TaskSource> = [.assignedIssue],
        isOpen: Bool = true,
        updatedOffset: TimeInterval = -600,
        lastActivityByCurrentUser: Bool = false,
        notificationThreadID: String? = nil,
        snoozeExpiredAt: Date? = nil
    ) -> TaskItem {
        TaskItem(
            canonicalID: TaskCanonicalID("issue:\(owner.lowercased())/right-meow#\(number)"),
            repoOwner: owner,
            repoName: "right-meow",
            kind: .issue,
            number: number,
            title: "Issue #\(number)",
            url: URL(string: "https://github.com/\(owner)/right-meow/issues/\(number)")!,
            authorLogin: author,
            sources: sources,
            isOpen: isOpen,
            updatedAt: now.addingTimeInterval(updatedOffset),
            lastHumanActivityAt: now.addingTimeInterval(updatedOffset),
            lastActivityByCurrentUser: lastActivityByCurrentUser,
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
        #expect(pr1?.components.contains { $0.signalID == "pr.authored.merge_conflict" } == false)
        #expect(pr1?.components.contains { $0.signalID == "pr.authored.ci_failing" } == false)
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
}
