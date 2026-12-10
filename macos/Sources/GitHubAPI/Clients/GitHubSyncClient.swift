package import Domain
package import Foundation

/// Implements scoped GitHub workspace reads:
/// 1. Concurrent single-search GraphQL work queries (`user:<login>` / `org:<org>`) with inline `PRHealth`
/// 2. Conditional REST `GET /notifications` (`If-Modified-Since` / `304` + `X-Poll-Interval`)
/// 3. REST `GET /agents/tasks` for Copilot cloud agent sessions
///
/// Work discovery lives here; conditional feeds and focused-task enrichment are in extensions,
/// and GraphQL documents live in `GitHubGraphQLQueries`.
package actor GitHubSyncClient: GitHubSyncProviding {
    let executor: GitHubRequestExecutor
    private let maxGraphQLPages: Int
    /// Page cap for Personal's "everything open in my repos" search. Its pages run sequentially and those items are
    /// low-priority filler, so the most recently updated ones are enough and keep the sync quick.
    private let maxNamespacePages: Int
    let maxRESTPages: Int
    let now: @Sendable () -> Date
    /// OAuth scopes granted to the current token; project board columns are only requested with `read:project`.
    let grantedScopes: @Sendable () async -> [String]

    package init(
        executor: GitHubRequestExecutor,
        maxGraphQLPages: Int = 5,
        maxNamespacePages: Int = 2,
        maxRESTPages: Int = 5,
        now: @escaping @Sendable () -> Date = Date.init,
        grantedScopes: @escaping @Sendable () async -> [String] = { [] }
    ) {
        self.executor = executor
        self.maxGraphQLPages = maxGraphQLPages
        self.maxNamespacePages = maxNamespacePages
        self.maxRESTPages = maxRESTPages
        self.now = now
        self.grantedScopes = grantedScopes
    }

    // MARK: - GraphQL Work Searches (one concurrent request per search)

    private struct WorkSearch: Sendable {
        let slice: WorkSearchSlice
        let query: String
    }

    private struct WorkSearchResult: Sendable {
        let items: [TaskItem]
        let isTruncated: Bool
        let partialErrors: [GitHubAPIError]
        let rateLimitCost: Int?
        let rateLimitRemaining: Int?
    }

    package func fetchWorkspaceWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkspaceWorkBatch
    {
        assertNotMainThread()
        let qualifier = Self.scopeSearchQualifier(for: scope)
        var searches = [
            WorkSearch(
                slice: .authoredPR,
                query: "is:pr is:open archived:false author:@me \(qualifier) sort:updated-desc"),
            WorkSearch(
                slice: .assignedPR,
                query: "is:pr is:open archived:false assignee:@me \(qualifier) sort:updated-desc"),
            WorkSearch(
                slice: .reviewRequested,
                query: "is:pr is:open archived:false review-requested:@me \(qualifier) sort:updated-desc"),
            WorkSearch(
                slice: .assignedIssue,
                query: "is:issue is:open archived:false assignee:@me \(qualifier) sort:updated-desc"),
            WorkSearch(
                slice: .mention,
                query: "is:open archived:false mentions:@me \(qualifier) sort:updated-desc"),
        ]
        if case .personal = scope {
            searches.append(
                WorkSearch(
                    slice: .ownedRepo,
                    query: "is:open archived:false \(qualifier) sort:updated-desc"))
        }
        let includeProjectStatus = GitHubAuthClient.canReadProjects(grantedScopes: await grantedScopes())
        let graphqlURL = await executor.baseURL.appendingPathComponent("graphql")
        let scopeOrganization: String? =
            if case .organization(let login) = scope { login } else { nil }

        // GitHub runs the searches inside one query one after another, so batching them regularly exceeded its 10 s
        // GraphQL timeout (HTTP 502). Concurrent single-search requests each stay well under it.
        let outcomes = await withTaskGroup(of: (Int, Result<WorkSearchResult, any Error>).self) { group in
            for (index, search) in searches.enumerated() {
                group.addTask {
                    do {
                        let result = try await self.fetchWorkSearch(
                            search,
                            currentUserLogin: currentUserLogin,
                            graphqlURL: graphqlURL,
                            includeProjectStatus: includeProjectStatus,
                            scopeOrganization: scopeOrganization
                        )
                        return (index, .success(result))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var collected: [(Int, Result<WorkSearchResult, any Error>)] = []
            for await outcome in group {
                collected.append(outcome)
            }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }

        var itemsBySlice: [WorkSearchSlice: [TaskItem]] = [:]
        var truncated: [WorkSearchSlice: Bool] = [:]
        var partialErrors: [GitHubAPIError] = []
        var failures: [any Error] = []
        var rateLimitCost: Int?
        var rateLimitRemaining: Int?
        for (search, outcome) in zip(searches, outcomes) {
            switch outcome {
            case .success(let result):
                itemsBySlice[search.slice] = result.items
                truncated[search.slice] = result.isTruncated
                partialErrors.append(contentsOf: result.partialErrors)
                if let cost = result.rateLimitCost {
                    rateLimitCost = (rateLimitCost ?? 0) + cost
                }
                if let remaining = result.rateLimitRemaining {
                    rateLimitRemaining = min(rateLimitRemaining ?? remaining, remaining)
                }
            case .failure(let error):
                if error is CancellationError {
                    throw error
                }
                if let apiError = error as? GitHubAPIError, case .unauthorized = apiError {
                    throw apiError
                }
                failures.append(error)
                // A failed search keeps its cached slice: storage only prunes complete (non-truncated) slices.
                truncated[search.slice] = true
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

        return WorkspaceWorkBatch(
            authoredPRs: itemsBySlice[.authoredPR] ?? [],
            assignedPRs: itemsBySlice[.assignedPR] ?? [],
            reviewRequestedPRs: itemsBySlice[.reviewRequested] ?? [],
            assignedIssues: itemsBySlice[.assignedIssue] ?? [],
            mentionedItems: itemsBySlice[.mention] ?? [],
            namespaceItems: itemsBySlice[.ownedRepo] ?? [],
            isTruncatedBySource: truncated,
            partialErrors: uniqueErrors,
            rateLimitCost: rateLimitCost,
            rateLimitRemaining: rateLimitRemaining
        )
    }

    /// Fetches up to `maxGraphQLPages` pages of one search. A page without `data` fails the search when nothing was
    /// collected yet; a missing or `null` search, or running out of pages, returns what was collected as truncated so
    /// the cached slice isn't pruned.
    private func fetchWorkSearch(
        _ search: WorkSearch,
        currentUserLogin: String,
        graphqlURL: URL,
        includeProjectStatus: Bool,
        scopeOrganization: String?
    ) async throws -> WorkSearchResult {
        let document = GitHubGraphQLQueries.workSearchPage(
            alias: search.slice.graphQLField, includeProjectStatus: includeProjectStatus)
        var cursor: String?
        var collectedNodes: [WorkNodeDTO] = []
        var errors: [GitHubAPIError] = []
        var cost: Int?
        var remaining: Int?

        func result(isTruncated: Bool) async throws -> WorkSearchResult {
            let resolved = try await resolveMergeStates(of: collectedNodes, graphqlURL: graphqlURL)
            let totalCost: Int? = resolved.cost.map { $0 + (cost ?? 0) } ?? cost
            return WorkSearchResult(
                items: resolved.nodes.compactMap {
                    SyncMappers.mapWorkNode($0, slice: search.slice, currentUserLogin: currentUserLogin)
                },
                isTruncated: isTruncated,
                partialErrors: errors,
                rateLimitCost: totalCost,
                rateLimitRemaining: resolved.remaining ?? remaining
            )
        }

        let pageLimit = search.slice == .ownedRepo ? min(maxNamespacePages, maxGraphQLPages) : maxGraphQLPages
        for _ in 0..<pageLimit {
            var variables = ["searchQuery": search.query]
            if let cursor {
                variables["afterCursor"] = cursor
            }
            let body = try JSONEncoder().encode(GraphQLRequestPayload(query: document, variables: variables))
            let response = try await executor.execute(
                method: "POST",
                url: graphqlURL,
                operation: "GraphQL WorkspaceWork \(search.slice.graphQLField)",
                body: body,
                isIdempotentRead: true
            )
            let decoded: WorkspaceWorkGraphQLResponseDTO
            do {
                decoded = try JSONDecoder().decode(WorkspaceWorkGraphQLResponseDTO.self, from: response.body)
            } catch {
                throw GitHubAPIError.decoding(
                    endpoint: "POST /graphql",
                    message: GitHubAPIError.describeDecodingError(error)
                )
            }
            let responseResetAt =
                decoded.data?.rateLimit.flatMap { SyncMappers.parseISO8601($0.resetAt) }
                ?? GitHubRequestExecutor.parseRateLimitReset(headers: response.headers, now: now())
            let headerSSO = GitHubRequestExecutor.headerValue("X-GitHub-SSO", in: response.headers)
                .map(GitHubRequestExecutor.parseSSOHeader)
            let pageErrors = SyncMappers.mapGraphQLErrors(
                decoded.errors ?? [],
                rateLimitResetAt: responseResetAt,
                ssoOrganization: headerSSO?.organization ?? scopeOrganization,
                ssoAuthorizationURL: headerSSO?.authorizationURL
            )
            errors.append(contentsOf: pageErrors)
            var hitRateLimit = false
            for error in pageErrors {
                if case .rateLimited(let resource, let resetAt, let isSecondary) = error {
                    hitRateLimit = true
                    await executor.recordRateLimited(
                        resource: resource,
                        resetAt: resetAt,
                        isSecondary: isSecondary
                    )
                }
            }
            guard let data = decoded.data else {
                if collectedNodes.isEmpty, let firstError = pageErrors.first {
                    throw firstError
                }
                return try await result(isTruncated: true)
            }
            if let rateLimit = data.rateLimit {
                cost = (cost ?? 0) + (rateLimit.cost ?? 0)
                remaining = rateLimit.remaining
                await executor.recordGraphQLRateLimit(
                    cost: rateLimit.cost,
                    remaining: rateLimit.remaining,
                    resetAt: SyncMappers.parseISO8601(rateLimit.resetAt)
                )
            }
            guard let connection = data.connection(for: search.slice) else {
                return try await result(isTruncated: true)
            }
            collectedNodes.append(contentsOf: connection.nodes.compactMap { $0 })
            if hitRateLimit {
                return try await result(isTruncated: true)
            }
            guard connection.pageInfo.hasNextPage, let next = connection.pageInfo.endCursor else {
                return try await result(isTruncated: false)
            }
            cursor = next
        }
        return try await result(isTruncated: true)
    }

    /// Fills in `mergeStateStatus` for PRs it can change the outcome for: open, non-draft, conflict-free, approved,
    /// with passing checks (the "Ready to merge" signal). Best effort: on failure those PRs stay unresolved.
    private func resolveMergeStates(
        of nodes: [WorkNodeDTO],
        graphqlURL: URL
    ) async throws -> (nodes: [WorkNodeDTO], cost: Int?, remaining: Int?) {
        let candidateIDs = nodes.filter(Self.needsMergeState).compactMap(\.id).filter(Self.isValidNodeID)
        guard !candidateIDs.isEmpty else { return (nodes, nil, nil) }

        var statuses: [String: String] = [:]
        var cost: Int?
        var remaining: Int?
        let batchSize = GitHubGraphQLQueries.mergeStateBatchSize
        for start in stride(from: 0, to: candidateIDs.count, by: batchSize) {
            let ids = Array(candidateIDs[start..<min(start + batchSize, candidateIDs.count)])
            let decoded: PullRequestMergeStatesGraphQLResponseDTO
            do {
                let body = try JSONEncoder().encode(
                    GraphQLRequestPayload(query: GitHubGraphQLQueries.pullRequestMergeStates(ids: ids), variables: [:]))
                let response = try await executor.execute(
                    method: "POST",
                    url: graphqlURL,
                    operation: "GraphQL PullRequestMergeStates (\(ids.count))",
                    body: body,
                    isIdempotentRead: true
                )
                decoded = try JSONDecoder().decode(PullRequestMergeStatesGraphQLResponseDTO.self, from: response.body)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                break
            }
            if let rateLimit = decoded.data?.rateLimit {
                cost = (cost ?? 0) + (rateLimit.cost ?? 0)
                remaining = rateLimit.remaining
                await executor.recordGraphQLRateLimit(
                    cost: rateLimit.cost,
                    remaining: rateLimit.remaining,
                    resetAt: SyncMappers.parseISO8601(rateLimit.resetAt)
                )
            }
            for node in decoded.data?.nodes ?? [] {
                if let id = node?.id, let status = node?.mergeStateStatus {
                    statuses[id] = status
                }
            }
        }

        let resolved = nodes.map { node -> WorkNodeDTO in
            guard let id = node.id, let status = statuses[id] else { return node }
            var updated = node
            updated.mergeStateStatus = status
            return updated
        }
        return (resolved, cost, remaining)
    }

    static func needsMergeState(_ node: WorkNodeDTO) -> Bool {
        node.typeName == "PullRequest"
            && node.mergeStateStatus == nil
            && node.state?.uppercased() == "OPEN"
            && node.isDraft != true
            && node.mergeable?.uppercased() == "MERGEABLE"
            && node.reviewDecision?.uppercased() == "APPROVED"
            && node.commits?.nodes.compactMap { $0 }.last?.commit?.statusCheckRollup?.state?.uppercased() == "SUCCESS"
    }

    private static func isValidNodeID(_ id: String) -> Bool {
        !id.isEmpty
            && id.unicodeScalars.allSatisfy {
                ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "_" || $0 == "-"
            }
    }

    static func scopeSearchQualifier(for scope: WorkspaceScope) -> String {
        switch scope {
        case .personal(let ownerLogin):
            "user:\(ownerLogin)"
        case .organization(let login):
            "org:\(login)"
        }
    }
}
