import Domain
import Foundation
import Testing

/// Seeded randomized checks of ranking invariants that example-based golden tests can't cover exhaustively.
@Suite("Ranking property tests")
struct RankingPropertyTests {
    private static let seeds: Range<UInt64> = 0..<200
    private let prioritizer = RuleBasedPrioritizer()
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("RankedTaskComparator is a strict weak ordering even when scores differ by less than the 0.001 tolerance")
    func comparatorIsStrictWeakOrdering() {
        for seed in Self.seeds {
            var rng = SeededGenerator(seed: seed)
            let tasks = (0..<8).map { index in
                RankedTask(
                    item: makeItem(number: index, updatedOffset: -Double(rng.int(4)) * 3_600, rng: &rng),
                    deterministicScore: 50 + Double(rng.int(10)) * 0.0004
                )
            }
            let less = RankedTaskComparator.areInIncreasingOrder
            for a in tasks {
                #expect(!less(a, a), "irreflexive, seed \(seed)")
                for b in tasks {
                    for c in tasks {
                        if less(a, b) && less(b, c) {
                            #expect(less(a, c), "transitive, seed \(seed)")
                        }
                        let abTied = !less(a, b) && !less(b, a)
                        let bcTied = !less(b, c) && !less(c, b)
                        if abTied && bcTied {
                            #expect(!less(a, c) && !less(c, a), "transitive ties, seed \(seed)")
                        }
                    }
                }
            }
            #expect(tasks.shuffled(using: &rng).sorted(by: less) == tasks.sorted(by: less), "seed \(seed)")
        }
    }

    @Test("rank is independent of input order and keeps scope, deferral, explainability, and sort invariants")
    func rankInvariants() {
        for seed in Self.seeds {
            var rng = SeededGenerator(seed: seed)
            let items = (0..<24).map { _ in makeItem(number: rng.int(16), rng: &rng) }
            let ids = items.map(\.canonicalID)
            let context = RankingContext(
                currentUserLogin: "abraham",
                scope: Bool.random(using: &rng) ? .personal(ownerLogin: "abraham") : .organization(login: "acme-org"),
                now: now,
                snoozedIDs: Set(ids.filter { _ in rng.int(8) == 0 }),
                skippedIDs: Set(ids.filter { _ in rng.int(8) == 0 })
            )
            let policy = makePolicy(rng: &rng)

            let ranked = prioritizer.rank(items: items, context: context, policy: policy)
            let reranked = prioritizer.rank(items: items.shuffled(using: &rng), context: context, policy: policy)
            #expect(ranked == reranked, "input order changed the ranking, seed \(seed)")

            #expect(Set(ranked.map(\.id)).count == ranked.count, "seed \(seed)")
            for task in ranked {
                #expect(context.scope.matches(repoOwner: task.item.repoOwner), "seed \(seed)")
                #expect(!context.snoozedIDs.contains(task.id) && !context.skippedIDs.contains(task.id), "seed \(seed)")
                let componentSum = task.components.reduce(0) { $0 + $1.delta }
                #expect(abs(componentSum - task.deterministicScore) < 0.002, "component sum, seed \(seed)")
                #expect(task.finalScore == task.deterministicScore, "seed \(seed)")
                #expect((1...3).contains(task.reasons.count), "seed \(seed)")
            }
            for (earlier, later) in zip(ranked, ranked.dropFirst()) {
                #expect(!RankedTaskComparator.areInIncreasingOrder(later, earlier), "sorted, seed \(seed)")
            }
        }
    }

    @Test("AI refinement only reorders tasks and keeps each score change within the tier cap")
    func aiRefinementInvariants() {
        for seed in Self.seeds {
            var rng = SeededGenerator(seed: seed)
            let items = (0..<16).map { number in makeItem(number: number, owner: "abraham", rng: &rng) }
            let context = RankingContext(currentUserLogin: "abraham", scope: .personal(ownerLogin: "abraham"), now: now)
            let ranked = prioritizer.rank(items: items, context: context, policy: .balanced)
            let tier: AICapabilityTier = Bool.random(using: &rng) ? .onDeviceSimple : .remoteComplex
            let cap = TaskAIRefinementGuardrails.maxDelta(for: tier)
            let refinements = ranked.filter { _ in Bool.random(using: &rng) }.map {
                AIRefinement(
                    canonicalID: $0.id.rawValue,
                    scoreDelta: Double.random(in: -40...40, using: &rng),
                    rationale: "seeded"
                )
            }
            let refinedIDs = Set(refinements.map(\.canonicalID))

            let refined = TaskAIRefinementGuardrails.apply(refinements: refinements, tier: tier, to: ranked)
            let reapplied = TaskAIRefinementGuardrails.apply(
                refinements: refinements, tier: tier, to: ranked.shuffled(using: &rng))

            #expect(refined == reapplied, "input order changed the refined ranking, seed \(seed)")
            #expect(Set(refined.map(\.id)) == Set(ranked.map(\.id)), "seed \(seed)")
            for task in refined {
                let delta = task.finalScore - task.deterministicScore
                #expect(abs(delta) <= cap + 1e-9, "seed \(seed)")
                if !refinedIDs.contains(task.id.rawValue) {
                    #expect(delta == 0, "seed \(seed)")
                }
            }
            for (earlier, later) in zip(refined, refined.dropFirst()) {
                #expect(!RankedTaskComparator.areInIncreasingOrder(later, earlier), "sorted, seed \(seed)")
            }
        }
    }

    @Test("FocusStabilizer only reorders, honors the pin, and switches passively only past hysteresis or a higher tier")
    func focusStabilizerInvariants() {
        let severities: [ReasonSeverity] = [.critical, .high, .normal, .info]
        for seed in Self.seeds {
            var rng = SeededGenerator(seed: seed)
            let ranked = (0..<6).map { number in
                let severity = severities[rng.int(severities.count)]
                let isCopilotWaiting = rng.int(6) == 0
                return RankedTask(
                    item: makeItem(number: number, rng: &rng),
                    primarySignalID: isCopilotWaiting ? .copilotWaitingForUser : .issueAssigned,
                    deterministicScore: Double(rng.int(120)),
                    reasons: [RankingReason(badgeText: "Reason", severity: severity, signalID: .issueAssigned)]
                )
            }.sorted(by: RankedTaskComparator.areInIncreasingOrder)
            let previousTopID =
                rng.int(5) == 0
                ? TaskCanonicalID("issue:abraham/repo#999") : ranked[rng.int(6)].id
            let isPinned = Bool.random(using: &rng)
            let applyPassiveHysteresis = Bool.random(using: &rng)

            let stabilized = FocusStabilizer.stabilize(
                ranked: ranked,
                previousTopID: previousTopID,
                isPinned: isPinned,
                applyPassiveHysteresis: applyPassiveHysteresis
            )

            let first: RankedTask = stabilized[0]
            let stabilizedRest: [RankedTask] = stabilized.filter { $0.id != first.id }
            let rankedRest: [RankedTask] = ranked.filter { $0.id != first.id }
            #expect(stabilizedRest == rankedRest, "seed \(seed)")
            #expect(first.id == ranked[0].id || first.id == previousTopID, "seed \(seed)")
            guard let previous = ranked.first(where: { $0.id == previousTopID }) else {
                #expect(stabilized == ranked, "seed \(seed)")
                continue
            }
            if isPinned {
                #expect(first.id == previousTopID, "pinned, seed \(seed)")
            } else if !applyPassiveHysteresis {
                #expect(stabilized == ranked, "seed \(seed)")
            } else if first.id != previousTopID {
                let contenderTier = FocusUrgencyTier.tier(for: first)
                let previousTier = FocusUrgencyTier.tier(for: previous)
                let margin: Double = first.finalScore - previous.finalScore
                let beatsByMargin = margin >= FocusStabilizer.passiveSwitchHysteresisPoints
                let entersHigherCriticalTier =
                    contenderTier >= FocusUrgencyTier.criticalPR && contenderTier > previousTier
                #expect(beatsByMargin || entersHigherCriticalTier, "passive switch, seed \(seed)")
            }
        }
    }

    // MARK: - Generators

    private func makePolicy(rng: inout SeededGenerator) -> RankingPolicy {
        let signals: [RankingSignalID] = [.issueAssigned, .prReviewRequestedDirect, .mentionDirect, .timeAdjustment]
        return RankingPolicy(
            preset: RankingPreset.allCases.randomElement(using: &rng)!,
            prioritizePRBlockers: Bool.random(using: &rng),
            prioritizeCopilotSessions: Bool.random(using: &rng),
            boostMentionsAndReviews: Bool.random(using: &rng),
            includeDraftPRs: Bool.random(using: &rng),
            signalMultipliers: Dictionary(
                uniqueKeysWithValues: signals.map { ($0, Double(rng.int(20) + 1) / 10) }
            )
        )
    }

    /// Random issue, PR, or Copilot session. Small `number` ranges make issues, PRs, and Copilot
    /// sessions collide on the same canonical key so deduplication is exercised too.
    private func makeItem(
        number: Int,
        owner: String? = nil,
        updatedOffset: TimeInterval? = nil,
        rng: inout SeededGenerator
    ) -> TaskItem {
        let owner = owner ?? (Bool.random(using: &rng) ? "abraham" : "acme-org")
        // Continuous ages exercise the overdue-review boost and notification decay, which produce near-equal scores.
        let offset = updatedOffset ?? -Double.random(in: 0...(10 * 86_400), using: &rng)
        let kindRoll = rng.int(6)
        let kind: TaskKind = kindRoll < 3 ? .pullRequest : (kindRoll < 5 ? .issue : .copilotSession)
        let pool: [TaskSource] =
            switch kind {
            case .pullRequest:
                [
                    .authoredPR, .assignedPR, .reviewRequestedDirectly, .reviewRequestedViaTeam(teamSlug: "core"),
                    .directMention, .unreadNotification(reason: .comment),
                    .unreadNotification(reason: .subscribed), .ownedRepository,
                ]
            case .issue:
                [.assignedIssue, .directMention, .unreadNotification(reason: .mention), .ownedRepository]
            default:
                [.copilotAgentTask(taskID: "task-\(number)")]
            }
        var sources = Set(pool.filter { _ in Bool.random(using: &rng) })
        if sources.isEmpty { sources.insert(pool[0]) }

        let copilotStates: [CopilotSessionState] = [.waitingForUser, .completed, .failed, .inProgress, .timedOut]
        let checks: [SignalAvailability<ChecksRollup>] = [
            .known(.passing), .known(.failing(count: 2)), .known(.pending), .unknown(reason: "rate limited"),
        ]
        let mergeable: [SignalAvailability<MergeableState>] = [
            .known(.clean), .known(.conflicting), .unknown(reason: "pending"),
        ]
        let decisions: [SignalAvailability<ReviewDecision>] = [
            .known(.approved), .known(.changesRequested), .unknown(reason: "none"),
        ]
        let canonicalID: TaskCanonicalID =
            switch kind {
            case .pullRequest: TaskCanonicalID("pr:\(owner)/repo#\(number)")
            case .issue: TaskCanonicalID("issue:\(owner)/repo#\(number)")
            default: TaskCanonicalID("copilot:task-\(number)")
            }
        let isBot = rng.int(5) == 0
        return TaskItem(
            canonicalID: canonicalID,
            repoOwner: owner,
            repoName: "repo",
            kind: kind,
            number: kind == .copilotSession ? nil : number,
            title: "Task \(number)",
            url: URL(string: "https://github.com/\(owner)/repo/issues/\(number)")!,
            authorLogin: isBot ? "dependabot[bot]" : (sources.contains(.authoredPR) ? "abraham" : "sara"),
            isAuthorBot: isBot,
            sources: sources,
            isOpen: rng.int(8) != 0,
            updatedAt: now.addingTimeInterval(offset),
            lastHumanActivityAt: now.addingTimeInterval(offset),
            lastActivityByCurrentUser: rng.int(4) == 0,
            prHealth: kind == .pullRequest
                ? PRHealth(
                    isDraft: rng.int(4) == 0,
                    mergeableState: mergeable.randomElement(using: &rng)!,
                    checksState: checks.randomElement(using: &rng)!,
                    reviewDecision: decisions.randomElement(using: &rng)!,
                    hasUnresolvedReviewThreads: .known(Bool.random(using: &rng)),
                    additions: rng.int(300),
                    deletions: rng.int(100)
                ) : nil,
            copilotState: kind == .copilotSession ? copilotStates.randomElement(using: &rng)! : nil,
            notificationThreadID: rng.int(4) == 0 ? "thread-\(number)" : nil
        )
    }
}

/// SplitMix64, so every failure reproduces from its printed seed.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func int(_ upperBound: Int) -> Int {
        Int(next(upperBound: UInt64(upperBound)))
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
