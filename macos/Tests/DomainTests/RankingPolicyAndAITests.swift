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

    @Test(
        "RankingPolicy clamps per-signal multipliers to 0.1...2.0, decodes legacy payloads, and scales all signal types"
    )
    func perSignalMultipliersClampDecodeAndRerank() async throws {
        // Every catalog signal has a unique ID and matches all configurable RankingSignalID cases.
        let ids = RankingPolicy.allSignals.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(Set(ids) == Set(RankingSignalID.allCases.filter { $0.definition != nil }))

        // Clamping, tenths rounding, and reset-to-default pruning.
        var policy = RankingPolicy.balanced
        policy.setMultiplier(0.0, for: .issueAssigned)
        #expect(policy.multiplier(for: .issueAssigned) == 0.1)
        policy.setMultiplier(3.5, for: .issueAssigned)
        #expect(policy.multiplier(for: .issueAssigned) == 2.0)
        policy.setMultiplier(1.0001, for: .issueAssigned)
        #expect(policy.signalMultipliers[.issueAssigned] == nil)
        #expect(policy.hasCustomSignalMultipliers == false)

        // Legacy saved preferences JSON without `signalMultipliers` decodes cleanly, and
        // persisted JSON object keys round-trip while ignoring unknown/retired signal keys.
        let legacyJSON = """
            {
              "preset": "balanced",
              "prioritizePRBlockers": true,
              "prioritizeCopilotSessions": true,
              "boostMentionsAndReviews": true,
              "includeDraftPRs": true
            }
            """
        let decodedLegacy = try JSONDecoder().decode(RankingPolicy.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy == .balanced)

        let unknownKeyJSON = """
            {
              "preset": "balanced",
              "prioritizePRBlockers": true,
              "prioritizeCopilotSessions": true,
              "boostMentionsAndReviews": true,
              "includeDraftPRs": true,
              "signalMultipliers": { "issue.assigned": 1.5, "retired.signal": 2.0 }
            }
            """
        let decodedUnknown = try JSONDecoder().decode(RankingPolicy.self, from: Data(unknownKeyJSON.utf8))
        #expect(decodedUnknown.signalMultipliers == [.issueAssigned: 1.5])

        // Scaling a primary signal (issue.assigned 2.0x = 100) overtakes direct review (75);
        // scaling a modifier (mod.parked 2.0x = -60) and time.adjustment (2.0x) scales their deltas proportionally.
        let ctx = RankingContext(currentUserLogin: "abraham", scope: .personal(ownerLogin: "abraham"), now: now)
        let assignedIssue = makeTask(owner: "abraham", number: 1, sources: [.assignedIssue])
        let parkedIssue = TaskItem(
            canonicalID: TaskCanonicalID("issue:abraham/repo#2"),
            repoOwner: "abraham",
            repoName: "repo",
            kind: .issue,
            number: 2,
            title: "Parked",
            url: URL(string: "https://github.com/abraham/repo/issues/2")!,
            authorLogin: "sara",
            sources: [.assignedIssue],
            updatedAt: now.addingTimeInterval(-600),
            lastHumanActivityAt: now.addingTimeInterval(-600),
            workflow: WorkflowMetadata(labels: ["Backlog"])
        )
        let directReview = makeTask(
            owner: "abraham", number: 3, kind: .pullRequest, sources: [.reviewRequestedDirectly])

        var tuned = RankingPolicy.balanced
        tuned.setMultiplier(2.0, for: .issueAssigned)
        tuned.setMultiplier(2.0, for: .modParked)
        tuned.setMultiplier(2.0, for: .timeAdjustment)

        let roundTripped = try JSONDecoder().decode(RankingPolicy.self, from: try JSONEncoder().encode(tuned))
        #expect(roundTripped == tuned)

        let ranked = await Task.detached {
            self.prioritizer.rank(items: [directReview, parkedIssue, assignedIssue], context: ctx, policy: tuned)
        }.value
        let byID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.id, $0) })

        #expect(ranked.first?.id == assignedIssue.canonicalID)
        #expect(
            byID[assignedIssue.canonicalID]?.components.first { $0.signalID == .issueAssigned }?.delta == 100.0
        )
        #expect(
            byID[assignedIssue.canonicalID]?.components.first { $0.signalID == .timeAdjustment }?.delta == 30.0
        )
        #expect(
            byID[parkedIssue.canonicalID]?.components.first { $0.signalID == .modParked }?.delta == -60.0
        )
    }

    @Test(
        "TaskAIRefinementGuardrails.apply shares RankedTaskComparator tie-breaking (human over bot, recency, diff size)"
    )
    func aiRefinementUsesSharedTieBreaker() async {
        let botItem = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/repo#1"),
            repoOwner: "abraham",
            repoName: "repo",
            kind: .pullRequest,
            number: 1,
            title: "Bot PR",
            url: URL(string: "https://github.com/abraham/repo/pull/1")!,
            authorLogin: "dependabot[bot]",
            isAuthorBot: true,
            sources: [.reviewRequestedDirectly],
            updatedAt: now,
            lastHumanActivityAt: now
        )
        let humanItem = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/repo#2"),
            repoOwner: "abraham",
            repoName: "repo",
            kind: .pullRequest,
            number: 2,
            title: "Human PR",
            url: URL(string: "https://github.com/abraham/repo/pull/2")!,
            authorLogin: "sara",
            isAuthorBot: false,
            sources: [.reviewRequestedDirectly],
            updatedAt: now,
            lastHumanActivityAt: now
        )
        let botRanked = RankedTask(item: botItem, deterministicScore: 50)
        let humanRanked = RankedTask(item: humanItem, deterministicScore: 50)

        // Apply equal +5 AI deltas so finalScore, primarySignalScore, and deterministicScore all tie -> human beats bot
        // even though bot has lexicographically smaller canonicalID ("#1" < "#2").
        let applied = await Task.detached {
            TaskAIRefinementGuardrails.apply(
                refinements: [
                    AIRefinement(canonicalID: botItem.canonicalID.rawValue, scoreDelta: 5, rationale: "Bot bump"),
                    AIRefinement(canonicalID: humanItem.canonicalID.rawValue, scoreDelta: 5, rationale: "Human bump"),
                ],
                tier: .onDeviceSimple,
                to: [botRanked, humanRanked]
            )
        }.value

        #expect(applied.map(\.id) == [humanItem.canonicalID, botItem.canonicalID])
    }

    @Test(
        "FocusStabilizer enforces hard pin, +12 hysteresis, and explicit critical-tier promotion (Copilot waiting > critical PR > high)"
    )
    func focusStabilizerTiersAndHysteresis() {
        let highA = RankedTask(
            item: makeTask(owner: "abraham", number: 1, kind: .pullRequest, sources: [.reviewRequestedDirectly]),
            primarySignalID: .prReviewRequestedDirect,
            deterministicScore: 75,
            reasons: [RankingReason(badgeText: "Review requested", severity: .high, signalID: .prReviewRequestedDirect)]
        )
        let highB = RankedTask(
            item: makeTask(owner: "abraham", number: 2, kind: .pullRequest, sources: [.authoredPR]),
            primarySignalID: .prAuthoredChangesRequested,
            deterministicScore: 85,
            reasons: [
                RankingReason(badgeText: "Changes requested", severity: .high, signalID: .prAuthoredChangesRequested)
            ]
        )
        let criticalPR = RankedTask(
            item: makeTask(owner: "abraham", number: 3, kind: .pullRequest, sources: [.authoredPR]),
            primarySignalID: .prAuthoredCIFailing,
            deterministicScore: 85,
            reasons: [RankingReason(badgeText: "1 check failing", severity: .critical, signalID: .prAuthoredCIFailing)]
        )
        let copilotWaiting = RankedTask(
            item: makeTask(
                owner: "abraham",
                number: 4,
                kind: .copilotSession,
                sources: [.copilotAgentTask(taskID: "t4")],
                copilotState: .waitingForUser
            ),
            primarySignalID: .copilotWaitingForUser,
            deterministicScore: 95,
            reasons: [
                RankingReason(
                    badgeText: "Copilot waiting for you", severity: .critical, signalID: .copilotWaitingForUser)
            ]
        )

        // Same .high tier within +12 pts -> passive hysteresis holds highA.
        let heldSameTier = FocusStabilizer.stabilize(
            ranked: [highB, highA],
            previousTopID: highA.id,
            isPinned: false,
            applyPassiveHysteresis: true
        )
        #expect(heldSameTier.first?.id == highA.id)

        // Higher critical tier (.criticalPR > .high) promotes even when gap is +10 (< +12).
        let promotedCritical = FocusStabilizer.stabilize(
            ranked: [criticalPR, highA],
            previousTopID: highA.id,
            isPinned: false,
            applyPassiveHysteresis: true
        )
        #expect(promotedCritical.first?.id == criticalPR.id)

        // Copilot waiting (.copilotWaiting > .criticalPR) preempts a failing-CI PR even when gap is +10 (< +12).
        let promotedCopilot = FocusStabilizer.stabilize(
            ranked: [copilotWaiting, criticalPR],
            previousTopID: criticalPR.id,
            isPinned: false,
            applyPassiveHysteresis: true
        )
        #expect(promotedCopilot.first?.id == copilotWaiting.id)

        // Hard pin overrides even a higher critical tier and > +12 pt gap.
        let hardPinned = FocusStabilizer.stabilize(
            ranked: [copilotWaiting, highA],
            previousTopID: highA.id,
            isPinned: true,
            applyPassiveHysteresis: false
        )
        #expect(hardPinned.first?.id == highA.id)
    }

    @Test(
        "Urgency counts every matched signal, so a critical signal without a visible badge still marks the task critical"
    )
    func urgencyIncludesSignalsBeyondVisibleReasons() async {
        // Review (75), mention, and unread activity outrank failing CI scaled to 0.1×, pushing it to the 4th badge.
        let pr = makeTask(
            owner: "abraham",
            number: 1,
            kind: .pullRequest,
            sources: [.authoredPR, .reviewRequestedDirectly, .directMention, .unreadNotification(reason: .comment)],
            checks: .known(.failing(count: 1))
        )
        let policy = RankingPolicy(signalMultipliers: [.prAuthoredCIFailing: 0.1])
        let ctx = RankingContext(currentUserLogin: "abraham", scope: .personal(ownerLogin: "abraham"), now: now)

        let ranked = await Task.detached {
            self.prioritizer.rank(items: [pr], context: ctx, policy: policy)
        }.value

        #expect(ranked.first?.components.contains { $0.signalID == .prAuthoredCIFailing } == true)
        #expect(ranked.first?.reasons.contains { $0.signalID == .prAuthoredCIFailing } == false)
        #expect(ranked.first?.urgency == .criticalPR)
    }

    @Test("An injected RankingTuning drives both score composition and rule evaluation")
    func injectedTuningReachesScoringAndRules() async {
        // Direct review (75) + direct mention (65 × 0.35 = 22.75) across two independent channels.
        let pr = makeTask(
            owner: "abraham", number: 1, kind: .pullRequest, sources: [.reviewRequestedDirectly, .directMention])
        let ctx = RankingContext(currentUserLogin: "abraham", scope: .personal(ownerLogin: "abraham"), now: now)
        var tuning = RankingTuning.default
        tuning.secondaryCap = 10
        tuning.multiSourcePointsPerExtraChannel = 9
        let prioritizer = RuleBasedPrioritizer(tuning: tuning)

        let ranked = await Task.detached {
            prioritizer.rank(items: [pr], context: ctx, policy: .balanced)
        }.value

        let components = ranked.first?.components ?? []
        let capDelta = components.first { $0.signalID == .secondaryCapAdjustment }?.delta ?? 0
        #expect(abs(capDelta - (10 - 22.75)) < 0.001)
        #expect(components.first { $0.signalID == .modMultiSource }?.delta == 9)
    }
}
