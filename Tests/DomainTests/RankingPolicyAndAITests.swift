import Domain
import Foundation
import Testing

@Suite("RankingPolicy & AI Refinement Guardrail Tests")
struct RankingPolicyAndAITests {
    private let prioritizer = RuleBasedPrioritizer()
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeTask(
        owner: String,
        number: Int,
        kind: TaskKind = .issue,
        sources: Set<TaskSource>,
        isDraft: Bool = false,
        mergeable: SignalAvailability<MergeableState> = .known(.clean),
        checks: SignalAvailability<ChecksRollup> = .known(.passing),
        reviewDecision: SignalAvailability<ReviewDecision> = .unknown(reason: "none"),
        copilotState: CopilotSessionState? = nil,
        notificationThreadID: String? = nil
    ) -> TaskItem {
        let prefix = (kind == .pullRequest) ? "pr" : (kind == .copilotSession ? "copilot" : "issue")
        return TaskItem(
            canonicalID: TaskCanonicalID("\(prefix):\(owner.lowercased())/repo#\(number)"),
            repoOwner: owner,
            repoName: "repo",
            kind: kind,
            number: kind == .copilotSession ? nil : number,
            title: "Task #\(number)",
            url: URL(string: "https://github.com/\(owner)/repo/issues/\(number)")!,
            authorLogin: kind == .pullRequest && sources.contains(.authoredPR) ? "abraham" : "sara",
            sources: sources,
            updatedAt: now.addingTimeInterval(-600),
            lastHumanActivityAt: now.addingTimeInterval(-600),
            prHealth: kind == .pullRequest
                ? PRHealth(
                    isDraft: isDraft,
                    mergeableState: mergeable,
                    checksState: checks,
                    reviewDecision: reviewDecision,
                    hasUnresolvedReviewThreads: .known(false)
                ) : nil,
            copilotState: copilotState,
            notificationThreadID: notificationThreadID
        )
    }

    @Test("Personal strictly excludes org repos and Organization strictly excludes user-owned repos")
    func strictScopeBoundaries() async {
        let personalItem = makeTask(owner: "abraham", number: 1, sources: [.assignedIssue])
        let orgItem = makeTask(owner: "acme-org", number: 2, sources: [.directMention, .assignedIssue])

        let personalContext = RankingContext(
            currentUserLogin: "abraham", scope: .personal(ownerLogin: "abraham"), now: now)
        let orgContext = RankingContext(currentUserLogin: "abraham", scope: .organization(login: "acme-org"), now: now)

        let personalRanked = await Task.detached {
            self.prioritizer.rank(items: [personalItem, orgItem], context: personalContext, policy: .balanced)
        }.value
        #expect(personalRanked.map(\.id.rawValue) == ["issue:abraham/repo#1"])

        let orgRanked = await Task.detached {
            self.prioritizer.rank(items: [personalItem, orgItem], context: orgContext, policy: .balanced)
        }.value
        #expect(orgRanked.map(\.id.rawValue) == ["issue:acme-org/repo#2"])
    }

    @Test("All RankingPolicy presets and boolean toggles measurably adjust ranking behavior")
    func presetsAndBooleanToggles() async {
        let ctx = RankingContext(currentUserLogin: "abraham", scope: .personal(ownerLogin: "abraham"), now: now)

        // 1. shipMyPRs boosts ready-to-merge PR (+15) above direct mention (65)
        let readyPR = makeTask(
            owner: "abraham",
            number: 1,
            kind: .pullRequest,
            sources: [.authoredPR],
            reviewDecision: .known(.approved)
        )
        let mention = makeTask(owner: "abraham", number: 2, sources: [.directMention])
        var shipPolicy = RankingPolicy.balanced
        shipPolicy.preset = .shipMyPRs
        let shipRanked = await Task.detached {
            self.prioritizer.rank(items: [mention, readyPR], context: ctx, policy: shipPolicy)
        }.value
        #expect(shipRanked.first?.id.rawValue == "pr:abraham/repo#1")

        // 2. inboxTriage boosts assigned issue (+10) & unread notifications (+15)
        let assigned = makeTask(owner: "abraham", number: 3, sources: [.assignedIssue])
        let teamReview = makeTask(
            owner: "abraham", number: 4, kind: .pullRequest, sources: [.reviewRequestedViaTeam(teamSlug: "core")])
        var triagePolicy = RankingPolicy.balanced
        triagePolicy.preset = .inboxTriage
        let triageRanked = await Task.detached {
            self.prioritizer.rank(items: [teamReview, assigned], context: ctx, policy: triagePolicy)
        }.value
        #expect(triageRanked.first?.id.rawValue == "issue:abraham/repo#3")
        #expect((triageRanked[0].finalScore - triageRanked[1].finalScore) >= 15)

        // 3. Disabling prioritizePRBlockers & prioritizeCopilotSessions demotes them below direct review
        let conflictPR = makeTask(
            owner: "abraham", number: 5, kind: .pullRequest, sources: [.authoredPR], mergeable: .known(.conflicting))
        let copilotWait = makeTask(
            owner: "abraham", number: 6, kind: .copilotSession, sources: [.copilotAgentTask(taskID: "t6")],
            copilotState: .waitingForUser)
        let directReview = makeTask(
            owner: "abraham", number: 7, kind: .pullRequest, sources: [.reviewRequestedDirectly])
        let demotedPolicy = RankingPolicy(
            preset: .balanced,
            prioritizePRBlockers: false,
            prioritizeCopilotSessions: false,
            boostMentionsAndReviews: true,
            includeDraftPRs: false
        )
        let quietDraft = makeTask(
            owner: "abraham", number: 8, kind: .pullRequest, sources: [.authoredPR], isDraft: true)
        let toggledRanked = await Task.detached {
            self.prioritizer.rank(
                items: [conflictPR, copilotWait, directReview, quietDraft], context: ctx, policy: demotedPolicy)
        }.value
        #expect(toggledRanked.first?.id.rawValue == "pr:abraham/repo#7")
        #expect(!toggledRanked.contains { $0.id.rawValue == "pr:abraham/repo#8" })
    }

    @Test(
        "TaskAIRefinementGuardrails rejects unknown/non-finite IDs, clamps deltas by tier, and applies annotations cleanly"
    )
    func aiGuardrailsValidationAndApplication() async {
        let taskA = RankedTask(
            item: makeTask(owner: "abraham", number: 1, sources: [.assignedIssue]),
            deterministicScore: 50
        )
        let taskB = RankedTask(
            item: makeTask(owner: "abraham", number: 2, sources: [.assignedIssue]),
            deterministicScore: 45
        )
        let allowed: Set<TaskCanonicalID> = [taskA.id, taskB.id]

        // Reject unknown/snoozed ID
        let badID = TaskAIRefinementGuardrails.validate(
            refinements: [
                AIRefinement(canonicalID: "issue:abraham/repo#999", scoreDelta: 10, rationale: "Hallucinated")
            ],
            allowedIDs: allowed,
            tier: .onDeviceSimple
        )
        if case .failure = badID {
            #expect(true)
        } else {
            Issue.record("Expected failure for unknown ID")
        }

        // Reject NaN delta
        let badNaN = TaskAIRefinementGuardrails.validate(
            refinements: [AIRefinement(canonicalID: taskB.id.rawValue, scoreDelta: .nan, rationale: "NaN")],
            allowedIDs: allowed,
            tier: .onDeviceSimple
        )
        if case .failure = badNaN {
            #expect(true)
        } else {
            Issue.record("Expected failure for NaN scoreDelta")
        }

        // Clamp +999 to +15 for .onDeviceSimple and promote taskB (45 + 15 = 60 > 50)
        let validated = TaskAIRefinementGuardrails.validate(
            refinements: [AIRefinement(canonicalID: taskB.id.rawValue, scoreDelta: 999, rationale: "Blocking release")],
            allowedIDs: allowed,
            tier: .onDeviceSimple
        )
        guard case .success(let clean) = validated else {
            Issue.record("Expected valid clamped refinement")
            return
        }
        #expect(clean[0].scoreDelta == 15.0)

        let applied = await Task.detached {
            TaskAIRefinementGuardrails.apply(refinements: clean, tier: .onDeviceSimple, to: [taskA, taskB])
        }.value
        #expect(applied.first?.id == taskB.id)
        #expect(applied.first?.finalScore == 60.0)
        #expect(
            applied.first?.aiAnnotation
                == AIAnnotation(rationale: "Blocking release", tier: .onDeviceSimple, scoreDelta: 15.0))
    }
}
