import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage
import Testing

@Suite("HydrationPlanner")
struct HydrationPlannerTests {
    private let now = Date(timeIntervalSince1970: 1_796_558_400)

    private func planned(
        _ number: Int,
        slices: Set<WorkSearchSlice>,
        sources: Set<TaskSource> = [],
        kind: TaskKind = .pullRequest,
        updatedAt: Date? = nil
    ) -> PlannedWorkNode {
        PlannedWorkNode(
            node: DiscoveredWorkNode(
                canonicalID: id(number),
                nodeID: "PR_\(number)",
                repoOwner: "acme",
                repoName: "api",
                kind: kind,
                number: number,
                isOpen: true,
                isDraft: false,
                updatedAt: updatedAt ?? now.addingTimeInterval(-3_600),
                sources: sources
            ),
            slices: slices
        )
    }

    private func id(_ number: Int) -> TaskCanonicalID {
        TaskCanonicalID("pr:acme/api#\(number)")
    }

    private func fresh(
        fetchedAgo seconds: TimeInterval,
        slowFetchedAgo: TimeInterval? = nil,
        contentBehind: Bool = false,
        checksPending: Bool = false
    ) -> NodeFetchState {
        let updatedAt = now.addingTimeInterval(-3_600)
        let fetchedAt = now.addingTimeInterval(-seconds)
        return NodeFetchState(
            updatedAt: updatedAt,
            contentUpdatedAt: contentBehind ? updatedAt.addingTimeInterval(-60) : updatedAt,
            fetchedAt: [
                .content: fetchedAt, .volatile: fetchedAt,
                .slowMetadata: now.addingTimeInterval(-(slowFetchedAgo ?? seconds)),
            ],
            isChecksPending: checksPending
        )
    }

    @Test("New nodes get every tier, changed content brings volatile with it, and fresh nodes are skipped")
    func tiersFollowCacheState() {
        let nodes = [planned(1, slices: [.mention]), planned(2, slices: [.mention]), planned(3, slices: [.mention])]
        let states = [id(2): fresh(fetchedAgo: 10, contentBehind: true), id(3): fresh(fetchedAgo: 10)]

        let requests = HydrationPlanner.requests(for: nodes, states: states, now: now)

        #expect(requests.map(\.nodeID) == ["PR_1", "PR_2"])
        #expect(requests[0].tiers == [.content, .volatile, .slowMetadata])
        #expect(requests[1].tiers == [.content, .volatile])
    }

    @Test(
        "Volatile TTL per §7, each checked just before and at its due time (TTL minus the 10 s tolerance)",
        arguments: [
            // (case, ttl)
            ("focused", 60.0), ("pending own PR", 120), ("own PR", 600), ("streamed review request", 600),
            ("review request", 900), ("mention", 900), ("issue", 600),
        ] as [(String, TimeInterval)]
    )
    func volatileTTLs(label: String, ttl: TimeInterval) {
        let node: PlannedWorkNode
        var checksPending = false
        var context = HydrationContext()
        switch label {
        case "focused":
            node = planned(1, slices: [.mention])
            context.focusedID = id(1)
        case "pending own PR":
            node = planned(1, slices: [.authoredPR])
            checksPending = true
        case "own PR": node = planned(1, slices: [.assignedPR])
        case "streamed review request":
            node = planned(1, slices: [.reviewRequested])
            context.streamedIDs = [id(1)]
        case "review request": node = planned(1, slices: [.reviewRequested])
        case "mention": node = planned(1, slices: [.mention])
        default: node = planned(1, slices: [.assignedIssue], kind: .issue)
        }
        func tiers(fetchedAgo age: TimeInterval) -> Set<FieldTier> {
            let state = fresh(fetchedAgo: age, slowFetchedAgo: 0, checksPending: checksPending)
            return Set(
                HydrationPlanner.requests(for: [node], states: [id(1): state], now: now, context: context)
                    .flatMap(\.tiers))
        }

        #expect(tiers(fetchedAgo: ttl - 11) == [], "\(label)")
        #expect(tiers(fetchedAgo: ttl - 10) == [.volatile], "\(label)")
    }

    @Test("Slow metadata refreshes every 30 minutes, and manual refresh ignores every TTL")
    func slowMetadataAndForceRefresh() {
        let nodes = [planned(1, slices: [.authoredPR]), planned(2, slices: [.mention])]
        let states = [id(1): fresh(fetchedAgo: 0, slowFetchedAgo: 1_790), id(2): fresh(fetchedAgo: 0)]

        let background = HydrationPlanner.requests(for: nodes, states: states, now: now)
        #expect(background.map(\.nodeID) == ["PR_1"])
        #expect(background.first?.tiers == [.slowMetadata])

        let manual = HydrationPlanner.requests(for: nodes, states: states, now: now, forceRefresh: true)
        #expect(manual.map(\.nodeID).sorted() == ["PR_1", "PR_2"])
        #expect(manual.allSatisfy { $0.tiers == [.volatile, .slowMetadata] })
    }

    @Test("The next due date is the earliest cached tier's TTL, so the scheduler can refresh between syncs")
    func nextDueDate() {
        let nodes = [planned(1, slices: [.authoredPR]), planned(2, slices: [.mention])]
        let states = [
            id(1): fresh(fetchedAgo: 30, checksPending: true),  // due 110 s after fetch → in 80 s
            id(2): fresh(fetchedAgo: 30),  // due 890 s after fetch
        ]

        #expect(HydrationPlanner.nextDueDate(for: nodes, states: states, now: now) == now.addingTimeInterval(80))
        // Focusing the mention makes it due 50 s after its fetch → in 20 s.
        #expect(
            HydrationPlanner.nextDueDate(
                for: nodes, states: states, now: now, context: HydrationContext(focusedID: id(2)))
                == now.addingTimeInterval(20))
        #expect(HydrationPlanner.nextDueDate(for: [], states: [:], now: now) == nil)
    }

    @Test("The focused card hydrates first, then direct review requests and the viewer's PRs, then mentions")
    func focusedFirst() {
        let nodes = [planned(1, slices: [.mention]), planned(2, slices: [.authoredPR])]

        let requests = HydrationPlanner.requests(
            for: nodes, states: [:], now: now, context: HydrationContext(focusedID: id(1)))

        #expect(requests.map(\.nodeID) == ["PR_1", "PR_2"])
    }

    @Test("Direct review requests and the viewer's PRs hydrate before mentions")
    func priorityOrder() {
        let nodes = [
            planned(1, slices: [.mention]),
            planned(2, slices: [.assignedIssue]),
            planned(3, slices: [.authoredPR]),
            planned(4, slices: [.reviewRequested], sources: [.reviewRequestedDirectly]),
        ]

        let requests = HydrationPlanner.requests(for: nodes, states: [:], now: now)

        #expect(requests.map(\.nodeID) == ["PR_4", "PR_3", "PR_2", "PR_1"])
    }
}
