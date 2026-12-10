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
        updatedAt: Date? = nil
    ) -> PlannedWorkNode {
        PlannedWorkNode(
            node: DiscoveredWorkNode(
                canonicalID: TaskCanonicalID("pr:acme/api#\(number)"),
                nodeID: "PR_\(number)",
                repoOwner: "acme",
                repoName: "api",
                kind: .pullRequest,
                number: number,
                isOpen: true,
                isDraft: false,
                updatedAt: updatedAt ?? now.addingTimeInterval(-3_600),
                sources: sources
            ),
            slices: slices
        )
    }

    private func fresh(fetchedAgo seconds: TimeInterval, contentBehind: Bool = false) -> NodeFetchState {
        let updatedAt = now.addingTimeInterval(-3_600)
        let fetchedAt = now.addingTimeInterval(-seconds)
        return NodeFetchState(
            updatedAt: updatedAt,
            contentUpdatedAt: contentBehind ? updatedAt.addingTimeInterval(-60) : updatedAt,
            fetchedAt: [.content: fetchedAt, .volatile: fetchedAt, .slowMetadata: fetchedAt]
        )
    }

    @Test("New nodes get every tier, changed content brings volatile with it, and fresh nodes are skipped")
    func tiersFollowCacheState() {
        let nodes = [planned(1, slices: [.mention]), planned(2, slices: [.mention]), planned(3, slices: [.mention])]
        let states = [
            TaskCanonicalID("pr:acme/api#2"): fresh(fetchedAgo: 10, contentBehind: true),
            TaskCanonicalID("pr:acme/api#3"): fresh(fetchedAgo: 10),
        ]

        let requests = HydrationPlanner.requests(for: nodes, states: states, now: now)

        #expect(requests.map(\.nodeID) == ["PR_1", "PR_2"])
        #expect(requests[0].tiers == [.content, .volatile, .slowMetadata])
        #expect(requests[1].tiers == [.content, .volatile])
    }

    @Test("Volatile TTL is shorter for the viewer's own PRs, and manual refresh ignores every TTL")
    func volatileTTLAndForceRefresh() {
        let nodes = [planned(1, slices: [.authoredPR]), planned(2, slices: [.reviewRequested])]
        let states = [
            TaskCanonicalID("pr:acme/api#1"): fresh(fetchedAgo: 300),
            TaskCanonicalID("pr:acme/api#2"): fresh(fetchedAgo: 300),
        ]

        let background = HydrationPlanner.requests(for: nodes, states: states, now: now)
        #expect(background.map(\.nodeID) == ["PR_1"])
        #expect(background.first?.tiers == [.volatile])

        let manual = HydrationPlanner.requests(for: nodes, states: states, now: now, forceRefresh: true)
        #expect(manual.map(\.nodeID).sorted() == ["PR_1", "PR_2"])
        #expect(manual.allSatisfy { $0.tiers == [.volatile, .slowMetadata] })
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
