package import Domain
package import Foundation
import GitHubAPI
import Storage

// MARK: - Volatile refresh between full syncs (docs/github-fetch-redesign.md §7)

extension WorkspaceCoordinator {
    package func setStreamedTasksProvider(_ provider: @escaping @Sendable () async -> Set<TaskCanonicalID>) {
        streamedTaskIDs = provider
    }

    /// When the earliest cached volatile or slow-metadata tier in the active workspace comes due, for `SyncScheduler`.
    /// Tiers never fetched aren't counted: the next full sync retries them, so a node GitHub stopped returning can't
    /// keep the scheduler waking up.
    package func nextVolatileRefreshDate() async -> Date? {
        assertNotMainThread()
        guard let scope = state.activeScope, plannedWorkScope == scope, !plannedWorkNodes.isEmpty else { return nil }
        let nodes = Array(plannedWorkNodes.values)
        guard let states = try? await cacheStore.nodeFetchStates(canonicalIDs: nodes.map(\.node.canonicalID)) else {
            return nil
        }
        return HydrationPlanner.nextDueDate(
            for: nodes.filter { states[$0.node.canonicalID] != nil },
            states: states,
            now: now(),
            policy: hydrationPolicy,
            context: await hydrationContext()
        )
    }

    /// Re-hydrates nodes from the latest discovery whose tiers are due, without running the searches again. Skipped
    /// while a full sync is in flight (it plans the same nodes).
    package func refreshVolatile() async {
        assertNotMainThread()
        guard let scope = state.activeScope, let login = currentUserLogin, syncInFlightEpoch == nil,
            plannedWorkScope == scope, !plannedWorkNodes.isEmpty
        else { return }
        let capturedEpoch = epoch
        let timestamp = now()
        let nodes = Array(plannedWorkNodes.values)
        guard let states = try? await cacheStore.nodeFetchStates(canonicalIDs: nodes.map(\.node.canonicalID)) else {
            return
        }
        let requests = HydrationPlanner.requests(
            for: nodes,
            states: states,
            now: timestamp,
            policy: hydrationPolicy,
            context: await hydrationContext()
        )
        guard !requests.isEmpty, capturedEpoch == epoch else { return }
        guard await hydrateNodes(requests, currentUserLogin: login, at: timestamp) else { return }
        await publishRefreshedQueue(scope: scope, currentUserLogin: login, capturedEpoch: capturedEpoch)
    }

    func hydrationContext() async -> HydrationContext {
        let focusedID: TaskCanonicalID? =
            if case .success(let queue, _) = state.loadState { queue.focusedTask?.item.canonicalID } else { nil }
        return HydrationContext(focusedID: focusedID, streamedIDs: await streamedTaskIDs())
    }

    /// Hydrates outside a full sync, writing each batch as it lands. Returns whether any node was written. Failures
    /// leave cached fields in place for the next sync; only `401` is acted on.
    func hydrateNodes(_ requests: [WorkHydrationRequest], currentUserLogin login: String, at timestamp: Date) async
        -> Bool
    {
        let cacheStore = self.cacheStore
        do {
            let result = try await syncClient.hydrateWork(requests, currentUserLogin: login) { batch in
                try? await cacheStore.upsertNodes(
                    accountLogin: login,
                    items: batch.items,
                    nodeIDs: batch.nodeIDs,
                    tiers: batch.tiers,
                    at: timestamp
                )
            }
            return result.hydratedCount > 0
        } catch let error as GitHubAPIError {
            if case .unauthorized = error {
                await onUnauthorized(.tokenExpiredOrRevoked)
            }
            return false
        } catch {
            return false
        }
    }

    /// Tiers an Event Streams event can change. Every hydration also selects identity (`state`, `updatedAt`), so a
    /// close or merge lands with any tier, and a bumped `updatedAt` marks content stale for the next sync.
    static func hydrationTiers(for eventTypes: Set<GitHubEventType>) -> Set<FieldTier> {
        var tiers: Set<FieldTier> = [.volatile]
        for event in eventTypes {
            switch event {
            case .pullRequestHeadChanged, .unknown:
                // New commits change the latest activity and diff stats.
                tiers.insert(.content)
            case .pullRequestCheckSuiteStatusChanged, .pullRequestMergeConflict, .pullRequestReviewSubmitted,
                .pullRequestStateChanged:
                break
            }
        }
        return tiers
    }
}
