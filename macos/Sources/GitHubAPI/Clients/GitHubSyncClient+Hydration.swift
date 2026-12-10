package import Domain
import Foundation

// MARK: - Discover → hydrate (docs/github-fetch-redesign.md §5–§6)

extension GitHubSyncClient {
    /// Target latency per hydration request; GitHub aborts GraphQL requests past 10 s.
    static let hydrationTargetMs: Double = 2_000
    /// Fixed cost of any GraphQL request, measured in Phase 0.
    static let hydrationOverheadMs: Double = 500
    /// A batch slower than this halves the profile's next batch size.
    static let hydrationSlowMs: Double = 3_500
    /// The first batch of a sync stays small so the likely top card is hydrated (and shown) quickly.
    static let firstHydrationBatchLimit = 4
    static let hydrationBatchSizeRange = 3...50
    /// Hydration requests in flight at once, to stay clear of GitHub's secondary rate limits.
    static let maxConcurrentHydrationRequests = 3

    package func discoverWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkDiscovery {
        assertNotMainThread()
        let searches = Self.workSearches(for: scope)
        let graphqlURL = await executor.baseURL.appendingPathComponent("graphql")
        let scopeOrganization: String? =
            if case .organization(let login) = scope { login } else { nil }

        // Identity-only searches are cheap, so all of them run concurrently (one request each in the common case).
        let outcomes = await withTaskGroup(of: (WorkSearchSlice, Result<SearchNodesPageSummary, any Error>).self) {
            group in
            for search in searches {
                group.addTask {
                    do {
                        let page = try await self.fetchSearchNodes(
                            search,
                            document: GitHubGraphQLQueries.discoverySearchPage(slice: search.slice),
                            operation: "GraphQL WorkspaceDiscovery \(search.slice.graphQLField)",
                            graphqlURL: graphqlURL,
                            scopeOrganization: scopeOrganization
                        )
                        var nodes = page.nodes.compactMap {
                            SyncMappers.mapDiscoveredNode($0, slice: search.slice, currentUserLogin: currentUserLogin)
                        }
                        var errors = page.errors
                        if search.slice == .reviewRequested {
                            let resolved = try await self.resolveReviewSources(
                                for: nodes, currentUserLogin: currentUserLogin, graphqlURL: graphqlURL)
                            nodes = resolved.nodes
                            errors += resolved.errors
                        }
                        return (
                            search.slice,
                            .success(
                                SearchNodesPageSummary(nodes: nodes, isTruncated: page.isTruncated, errors: errors)
                            )
                        )
                    } catch {
                        return (search.slice, .failure(error))
                    }
                }
            }
            var collected: [(WorkSearchSlice, Result<SearchNodesPageSummary, any Error>)] = []
            for await outcome in group {
                collected.append(outcome)
            }
            return collected
        }

        var nodesBySlice: [WorkSearchSlice: [DiscoveredWorkNode]] = [:]
        var truncated: [WorkSearchSlice: Bool] = [:]
        var partialErrors: [GitHubAPIError] = []
        var failures: [any Error] = []
        for (slice, outcome) in outcomes {
            switch outcome {
            case .success(let summary):
                nodesBySlice[slice] = summary.nodes
                truncated[slice] = summary.isTruncated
                partialErrors.append(contentsOf: summary.errors)
            case .failure(let error):
                if error is CancellationError {
                    throw error
                }
                if let apiError = error as? GitHubAPIError, case .unauthorized = apiError {
                    throw apiError
                }
                failures.append(error)
                partialErrors.append(
                    error as? GitHubAPIError ?? .network(code: -1, message: error.localizedDescription))
            }
        }
        if failures.count == searches.count, let firstFailure = failures.first {
            throw firstFailure
        }
        var uniqueErrors: [GitHubAPIError] = []
        for error in partialErrors where !uniqueErrors.contains(error) {
            uniqueErrors.append(error)
        }
        return WorkDiscovery(nodesBySlice: nodesBySlice, isTruncatedBySlice: truncated, partialErrors: uniqueErrors)
    }

    package func hydrateWork(
        _ requests: [WorkHydrationRequest],
        currentUserLogin: String,
        onBatch: @escaping @Sendable (WorkHydrationBatch) async -> Void
    ) async throws -> WorkHydrationResult {
        assertNotMainThread()
        let includeProjectStatus = GitHubAuthClient.canReadProjects(grantedScopes: await grantedScopes())
        let graphqlURL = await executor.baseURL.appendingPathComponent("graphql")
        var queue = HydrationQueue(requests: requests, includeProjectStatus: includeProjectStatus)
        guard !queue.isEmpty else { return WorkHydrationResult() }
        let progress = HydrationProgress(remaining: queue.count)
        var isFirstBatch = true
        let batchSize = { (profile: HydrationProfile) -> Int in
            let size = self.hydrationBatchSize(for: profile)
            guard isFirstBatch else { return size }
            isFirstBatch = false
            return min(size, Self.firstHydrationBatchLimit)
        }

        var hydratedCount = 0
        var requestCount = 0
        var partialErrors: [GitHubAPIError] = []
        try await withThrowingTaskGroup(of: HydrationBatchOutcome.self) { group in
            var inFlight = 0
            while inFlight < Self.maxConcurrentHydrationRequests,
                let next = queue.nextBatch(batchSize: batchSize)
            {
                group.addTask {
                    try await self.fetchHydrationBatch(
                        next, currentUserLogin: currentUserLogin, graphqlURL: graphqlURL, splitOnFailure: true,
                        progress: progress, onBatch: onBatch)
                }
                inFlight += 1
            }
            while let outcome = try await group.next() {
                hydratedCount += outcome.hydratedCount
                requestCount += outcome.requestCount
                partialErrors.append(contentsOf: outcome.errors)
                // Cut the next batch only now, so it uses the cost observed so far.
                if let next = queue.nextBatch(batchSize: batchSize) {
                    group.addTask {
                        try await self.fetchHydrationBatch(
                            next, currentUserLogin: currentUserLogin, graphqlURL: graphqlURL, splitOnFailure: true,
                            progress: progress, onBatch: onBatch)
                    }
                }
            }
        }
        var uniqueErrors: [GitHubAPIError] = []
        for error in partialErrors where !uniqueErrors.contains(error) {
            uniqueErrors.append(error)
        }
        return WorkHydrationResult(
            hydratedCount: hydratedCount, requestCount: requestCount, partialErrors: uniqueErrors)
    }

    // MARK: - Review-request sources

    /// Direct vs. team review requests for discovered review-requested PRs. Only PRs that are new or whose `updatedAt`
    /// moved are looked up (`nodes(ids:)`, concurrently in batches); the rest reuse cached sources. A failed lookup
    /// keeps the previously resolved sources, falling back to a direct request.
    func resolveReviewSources(
        for nodes: [DiscoveredWorkNode],
        currentUserLogin: String,
        graphqlURL: URL
    ) async throws -> (nodes: [DiscoveredWorkNode], errors: [GitHubAPIError]) {
        let cached = reviewSourceCache[currentUserLogin] ?? [:]
        let stale = nodes.filter { cached[$0.nodeID]?.updatedAt != $0.updatedAt }.map(\.nodeID)
            .filter(Self.isValidNodeID)
        let batchSize = GitHubGraphQLQueries.reviewSourcesBatchSize
        let batches = stride(from: 0, to: stale.count, by: batchSize).map {
            Array(stale[$0..<min($0 + batchSize, stale.count)])
        }
        var fetched: [String: Set<TaskSource>] = [:]
        var errors: [GitHubAPIError] = []
        try await withThrowingTaskGroup(of: Result<[String: Set<TaskSource>], GitHubAPIError>.self) { group in
            for ids in batches {
                group.addTask {
                    try await self.fetchReviewSources(
                        ids: ids, currentUserLogin: currentUserLogin, graphqlURL: graphqlURL)
                }
            }
            for try await result in group {
                switch result {
                case .success(let sources): fetched.merge(sources) { _, new in new }
                case .failure(let error): errors.append(error)
                }
            }
        }

        var updatedCache: [String: ReviewSourcesEntry] = [:]
        let resolved = nodes.map { node -> DiscoveredWorkNode in
            let sources: Set<TaskSource>
            if let fresh = fetched[node.nodeID] {
                sources = fresh
                updatedCache[node.nodeID] = ReviewSourcesEntry(updatedAt: node.updatedAt, sources: fresh)
            } else if let previous = cached[node.nodeID] {
                sources = previous.sources
                updatedCache[node.nodeID] = previous
            } else {
                sources = node.sources
            }
            return DiscoveredWorkNode(
                canonicalID: node.canonicalID,
                nodeID: node.nodeID,
                repoOwner: node.repoOwner,
                repoName: node.repoName,
                kind: node.kind,
                number: node.number,
                isOpen: node.isOpen,
                isDraft: node.isDraft,
                updatedAt: node.updatedAt,
                sources: sources
            )
        }
        reviewSourceCache[currentUserLogin] = updatedCache
        return (resolved, errors)
    }

    private func fetchReviewSources(ids: [String], currentUserLogin: String, graphqlURL: URL) async throws
        -> Result<[String: Set<TaskSource>], GitHubAPIError>
    {
        do {
            let document = GitHubGraphQLQueries.nodes(
                ids: ids, profile: .reviewRequestSources, operationName: "ReviewRequestSources")
            let response = try await executor.execute(
                method: "POST",
                url: graphqlURL,
                operation: "GraphQL ReviewRequestSources (\(ids.count))",
                body: try JSONEncoder().encode(GraphQLRequestPayload(query: document, variables: [:])),
                isIdempotentRead: true
            )
            let decoded = try JSONDecoder().decode(NodesGraphQLResponseDTO.self, from: response.body)
            let errors = await recordGraphQLErrors(
                decoded.errors ?? [], rateLimit: decoded.data?.rateLimit, response: response, scopeOrganization: nil)
            var sources: [String: Set<TaskSource>] = [:]
            for node in (decoded.data?.nodes ?? []).compactMap({ $0 }) {
                guard let id = node.id, node.reviewRequests != nil else { continue }
                sources[id] = SyncMappers.extractReviewRequestSources(
                    from: node.reviewRequests, currentUserLogin: currentUserLogin)
            }
            if sources.isEmpty, let first = errors.first {
                return .failure(first)
            }
            return .success(sources)
        } catch let error as GitHubAPIError where !Self.isFatal(error) {
            return .failure(error)
        } catch is DecodingError {
            return .failure(.decoding(endpoint: "POST /graphql", message: "ReviewRequestSources"))
        }
    }

    // MARK: - Batching

    func hydrationBatchSize(for profile: HydrationProfile) -> Int {
        let perNode = hydrationPerNodeMs[profile.key] ?? profile.estimatedPerNodeMs
        let size = Int((Self.hydrationTargetMs - Self.hydrationOverheadMs) / max(perNode, 1))
        return min(max(size, Self.hydrationBatchSizeRange.lowerBound), Self.hydrationBatchSizeRange.upperBound)
    }

    /// EWMA of observed per-node cost; a slow or failed batch at least doubles it (halving the next batch).
    func recordHydrationCost(profile: HydrationProfile, elapsedMs: Double?, nodeCount: Int) {
        let previous = hydrationPerNodeMs[profile.key] ?? profile.estimatedPerNodeMs
        guard let elapsedMs else {
            hydrationPerNodeMs[profile.key] = previous * 2
            return
        }
        let observed = max(elapsedMs - Self.hydrationOverheadMs, 0) / Double(max(nodeCount, 1))
        var updated = previous * 0.7 + observed * 0.3
        if elapsedMs > Self.hydrationSlowMs {
            updated = max(updated, previous * 2)
        }
        hydrationPerNodeMs[profile.key] = updated
    }

    private func fetchHydrationBatch(
        _ batch: HydrationBatchPlan,
        currentUserLogin: String,
        graphqlURL: URL,
        splitOnFailure: Bool,
        progress: HydrationProgress,
        onBatch: @escaping @Sendable (WorkHydrationBatch) async -> Void
    ) async throws -> HydrationBatchOutcome {
        let start = ContinuousClock.now
        let response: HTTPResponse
        do {
            let document = GitHubGraphQLQueries.nodes(
                ids: batch.requests.map(\.nodeID).filter(Self.isValidNodeID),
                profile: batch.profile.fields,
                operationName: "WorkHydration"
            )
            let body = try JSONEncoder().encode(GraphQLRequestPayload(query: document, variables: [:]))
            // No same-size retries: a timed-out batch is split instead (below).
            response = try await executor.execute(
                method: "POST",
                url: graphqlURL,
                operation: "GraphQL WorkHydration \(batch.profile.label) (\(batch.requests.count))",
                body: body,
                isIdempotentRead: false
            )
        } catch let error as GitHubAPIError where Self.isTimeoutLike(error) {
            recordHydrationCost(profile: batch.profile, elapsedMs: nil, nodeCount: batch.requests.count)
            guard splitOnFailure else {
                await progress.complete(batch.requests.count)
                return HydrationBatchOutcome(hydratedCount: 0, requestCount: 1, errors: [error])
            }
            var outcome = HydrationBatchOutcome(hydratedCount: 0, requestCount: 1, errors: [])
            for half in batch.halves() {
                let retried = try await fetchHydrationBatch(
                    half,
                    currentUserLogin: currentUserLogin,
                    graphqlURL: graphqlURL,
                    splitOnFailure: false,
                    progress: progress,
                    onBatch: onBatch
                )
                outcome = outcome.adding(retried)
            }
            return outcome
        } catch let error as GitHubAPIError where !Self.isFatal(error) {
            await progress.complete(batch.requests.count)
            return HydrationBatchOutcome(hydratedCount: 0, requestCount: 1, errors: [error])
        }
        let elapsed = start.duration(to: .now)
        let elapsedMs = Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15

        let decoded: NodesGraphQLResponseDTO
        do {
            decoded = try JSONDecoder().decode(NodesGraphQLResponseDTO.self, from: response.body)
        } catch {
            let decodingError = GitHubAPIError.decoding(
                endpoint: "POST /graphql", message: GitHubAPIError.describeDecodingError(error))
            await progress.complete(batch.requests.count)
            return HydrationBatchOutcome(hydratedCount: 0, requestCount: 1, errors: [decodingError])
        }
        let errors = await recordGraphQLErrors(
            decoded.errors ?? [],
            rateLimit: decoded.data?.rateLimit,
            response: response,
            scopeOrganization: nil
        )
        var nodes = (decoded.data?.nodes ?? []).compactMap { $0 }
        recordHydrationCost(profile: batch.profile, elapsedMs: elapsedMs, nodeCount: max(nodes.count, 1))

        var requestCount = 1
        if batch.tiers.contains(.volatile), batch.profile.kind == .pullRequest {
            let resolved = try await resolveMergeStates(of: nodes, graphqlURL: graphqlURL)
            nodes = resolved.nodes
            requestCount += resolved.requestCount
        }
        let items = nodes.compactMap { SyncMappers.mapWorkNode($0, slice: nil, currentUserLogin: currentUserLogin) }
        let nodeIDs = Dictionary(
            batch.requests.map { ($0.canonicalID, $0.nodeID) }, uniquingKeysWith: { first, _ in first })
        let remaining = await progress.complete(batch.requests.count)
        if !items.isEmpty {
            await onBatch(
                WorkHydrationBatch(items: items, tiers: batch.tiers, nodeIDs: nodeIDs, remainingRequestCount: remaining)
            )
        }
        return HydrationBatchOutcome(hydratedCount: items.count, requestCount: requestCount, errors: errors)
    }

    private static func isTimeoutLike(_ error: GitHubAPIError) -> Bool {
        switch error {
        case .serverError(let statusCode, _): [502, 503, 504].contains(statusCode)
        case .network(let code, _): code == URLError.timedOut.rawValue
        default: false
        }
    }

    /// Errors that abort the whole sync rather than one batch.
    private static func isFatal(_ error: GitHubAPIError) -> Bool {
        if case .unauthorized = error { return true }
        return false
    }
}

struct ReviewSourcesEntry: Sendable {
    let updatedAt: Date
    let sources: Set<TaskSource>
}

/// Requests still waiting for a batch to finish, so callers can tell the last batch apart.
actor HydrationProgress {
    private var remaining: Int

    init(remaining: Int) {
        self.remaining = remaining
    }

    @discardableResult
    func complete(_ count: Int) -> Int {
        remaining = max(remaining - count, 0)
        return remaining
    }
}

struct SearchNodesPageSummary: Sendable {
    let nodes: [DiscoveredWorkNode]
    let isTruncated: Bool
    let errors: [GitHubAPIError]
}

/// Field set and cost identity for a group of nodes hydrated with one document.
struct HydrationProfile: Hashable, Sendable {
    let kind: WorkNodeKind
    let tiers: Set<FieldTier>
    let fields: WorkFieldProfile

    var key: String {
        let names = fields.fields(for: kind).map(\.rawValue).sorted().joined(separator: ",")
        return "\(kind.rawValue):\(names)"
    }

    var label: String {
        "\(kind == .pullRequest ? "PR" : "Issue") \(tiers.sorted().map { "\($0)" }.joined(separator: "+"))"
    }

    var estimatedPerNodeMs: Double {
        fields.fields(for: kind).reduce(0) { $0 + $1.estimatedCostMs }
    }
}

struct HydrationBatchPlan: Sendable {
    let profile: HydrationProfile
    let requests: [WorkHydrationRequest]

    var tiers: Set<FieldTier> { profile.tiers }

    func halves() -> [HydrationBatchPlan] {
        guard requests.count > 1 else { return [self] }
        let middle = requests.count / 2
        return [
            HydrationBatchPlan(profile: profile, requests: Array(requests[..<middle])),
            HydrationBatchPlan(profile: profile, requests: Array(requests[middle...])),
        ]
    }
}

struct HydrationBatchOutcome: Sendable {
    let hydratedCount: Int
    let requestCount: Int
    let errors: [GitHubAPIError]

    func adding(_ other: HydrationBatchOutcome) -> HydrationBatchOutcome {
        HydrationBatchOutcome(
            hydratedCount: hydratedCount + other.hydratedCount,
            requestCount: requestCount + other.requestCount,
            errors: errors + other.errors
        )
    }
}

/// Requests grouped by hydration profile; batches are cut lazily so each takes the current adaptive size and the
/// highest-priority (earliest) remaining request goes first.
struct HydrationQueue {
    private var groups: [(profile: HydrationProfile, pending: [(index: Int, request: WorkHydrationRequest)])] = []

    init(requests: [WorkHydrationRequest], includeProjectStatus: Bool) {
        var indexByKey: [HydrationProfile: Int] = [:]
        for (index, request) in requests.enumerated() where !request.tiers.isEmpty {
            guard let kind = WorkNodeKind(taskKind: request.kind) else { continue }
            let profile = HydrationProfile(
                kind: kind,
                tiers: request.tiers,
                fields: .hydration(
                    kind: kind, slices: request.slices, tiers: request.tiers,
                    includeProjectStatus: includeProjectStatus)
            )
            if let existing = indexByKey[profile] {
                groups[existing].pending.append((index, request))
            } else {
                indexByKey[profile] = groups.count
                groups.append((profile, [(index, request)]))
            }
        }
    }

    var isEmpty: Bool { groups.allSatisfy { $0.pending.isEmpty } }
    var count: Int { groups.reduce(0) { $0 + $1.pending.count } }

    mutating func nextBatch(batchSize: (HydrationProfile) -> Int) -> HydrationBatchPlan? {
        guard
            let groupIndex = groups.indices
                .filter({ !groups[$0].pending.isEmpty })
                .min(by: { groups[$0].pending[0].index < groups[$1].pending[0].index })
        else { return nil }
        let profile = groups[groupIndex].profile
        let count = min(batchSize(profile), groups[groupIndex].pending.count)
        let taken = groups[groupIndex].pending.prefix(count).map(\.request)
        groups[groupIndex].pending.removeFirst(count)
        return HydrationBatchPlan(profile: profile, requests: taken)
    }
}

extension WorkNodeKind {
    init?(taskKind: TaskKind) {
        switch taskKind {
        case .pullRequest: self = .pullRequest
        case .issue: self = .issue
        case .copilotSession, .notificationOnly: return nil
        }
    }
}
