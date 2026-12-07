package import Domain
package import Foundation

/// Implements scoped GitHub workspace reads:
/// 1. Batched 5-alias GraphQL work query (`user:<login>` / `org:<org>`) with inline `PRHealth`
/// 2. Conditional REST `GET /notifications` (`If-Modified-Since` / `304` + `X-Poll-Interval`)
/// 3. REST `GET /agents/tasks` for Copilot cloud agent sessions
///
/// Work discovery lives here; conditional feeds and focused-task enrichment are in extensions,
/// and GraphQL documents live in `GitHubGraphQLQueries`.
package actor GitHubSyncClient: GitHubSyncProviding {
    let executor: GitHubRequestExecutor
    private let maxGraphQLPages: Int
    let maxRESTPages: Int
    let now: @Sendable () -> Date
    /// OAuth scopes granted to the current token; project board columns are only requested with `read:project`.
    private let grantedScopes: @Sendable () async -> [String]

    package init(
        executor: GitHubRequestExecutor,
        maxGraphQLPages: Int = 3,
        maxRESTPages: Int = 5,
        now: @escaping @Sendable () -> Date = Date.init,
        grantedScopes: @escaping @Sendable () async -> [String] = { [] }
    ) {
        self.executor = executor
        self.maxGraphQLPages = maxGraphQLPages
        self.maxRESTPages = maxRESTPages
        self.now = now
        self.grantedScopes = grantedScopes
    }

    // MARK: - Batched GraphQL Work Query (5 aliases for orgs; +namespaceItems for personal repos)

    package func fetchWorkspaceWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkspaceWorkBatch
    {
        assertNotMainThread()
        let qualifier = Self.scopeSearchQualifier(for: scope)
        let isPersonal: Bool =
            switch scope {
            case .personal: true
            case .organization: false
            }

        var queries: [String: String] = [
            "authoredPRsQuery": "is:pr is:open archived:false author:@me \(qualifier) sort:updated-desc",
            "assignedPRsQuery": "is:pr is:open archived:false assignee:@me \(qualifier) sort:updated-desc",
            "reviewRequestedPRsQuery":
                "is:pr is:open archived:false review-requested:@me \(qualifier) sort:updated-desc",
            "assignedIssuesQuery": "is:issue is:open archived:false assignee:@me \(qualifier) sort:updated-desc",
            "mentionedItemsQuery": "is:open archived:false mentions:@me \(qualifier) sort:updated-desc",
        ]
        if isPersonal {
            queries["namespaceItemsQuery"] = "is:open archived:false \(qualifier) sort:updated-desc"
        }

        let includeProjectStatus = GitHubAuthClient.canReadProjects(grantedScopes: await grantedScopes())
        let queryDocument =
            isPersonal
            ? GitHubGraphQLQueries.batchedPersonalWorkspaceWork(includeProjectStatus: includeProjectStatus)
            : GitHubGraphQLQueries.batchedWorkspaceWork(includeProjectStatus: includeProjectStatus)
        let payload = GraphQLRequestPayload(query: queryDocument, variables: queries)
        let body = try JSONEncoder().encode(payload)
        let graphqlURL = await executor.baseURL.appendingPathComponent("graphql")

        let response = try await executor.execute(
            method: "POST",
            url: graphqlURL,
            operation: "GraphQL WorkspaceWorkQuery",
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

        var partialErrors = SyncMappers.mapGraphQLErrors(decoded.errors ?? [])
        guard let data = decoded.data else {
            if let firstError = partialErrors.first {
                throw firstError
            }
            throw GitHubAPIError.decoding(endpoint: "POST /graphql", message: "Missing GraphQL data")
        }

        if let rl = data.rateLimit {
            await executor.recordGraphQLRateLimit(
                cost: rl.cost,
                remaining: rl.remaining,
                resetAt: SyncMappers.parseISO8601(rl.resetAt)
            )
        }

        var authored = mapConnection(data.authoredPRs, alias: .authoredPR, user: currentUserLogin)
        var assignedPRs = mapConnection(data.assignedPRs, alias: .assignedPR, user: currentUserLogin)
        var reviewRequested = mapConnection(data.reviewRequestedPRs, alias: .reviewRequestedPR, user: currentUserLogin)
        var assignedIssues = mapConnection(data.assignedIssues, alias: .assignedIssue, user: currentUserLogin)
        var mentioned = mapConnection(data.mentionedItems, alias: .mentioned, user: currentUserLogin)
        var namespaceItems =
            isPersonal ? mapConnection(data.namespaceItems, alias: .namespaceItem, user: currentUserLogin) : []

        var truncated: [String: Bool] = [:]

        // Follow cursor pagination only for aliases that reported hasNextPage == true (up to maxGraphQLPages).
        var followUps: [(key: String, query: String, alias: WorkAliasKind, connection: SearchConnectionDTO?)] = [
            ("authored_pr", queries["authoredPRsQuery"]!, .authoredPR, data.authoredPRs),
            ("assigned_pr", queries["assignedPRsQuery"]!, .assignedPR, data.assignedPRs),
            ("review_requested", queries["reviewRequestedPRsQuery"]!, .reviewRequestedPR, data.reviewRequestedPRs),
            ("assigned_issue", queries["assignedIssuesQuery"]!, .assignedIssue, data.assignedIssues),
            ("mention", queries["mentionedItemsQuery"]!, .mentioned, data.mentionedItems),
        ]
        if isPersonal, let namespaceQuery = queries["namespaceItemsQuery"] {
            followUps.append(("owned_repo", namespaceQuery, .namespaceItem, data.namespaceItems))
        }

        for entry in followUps {
            guard let conn = entry.connection else {
                // A null/missing alias is a failed search, not an empty one: mark it incomplete so storage
                // keeps the previously cached slice instead of pruning it.
                truncated[entry.key] = true
                continue
            }
            guard conn.pageInfo.hasNextPage, let cursor = conn.pageInfo.endCursor else {
                truncated[entry.key] = false
                continue
            }
            let extra = try await paginateSingleAlias(
                searchQuery: entry.query,
                alias: entry.alias,
                startCursor: cursor,
                currentUserLogin: currentUserLogin,
                graphqlURL: graphqlURL,
                includeProjectStatus: includeProjectStatus
            )
            truncated[entry.key] = extra.isTruncated
            partialErrors.append(contentsOf: extra.partialErrors)
            switch entry.alias {
            case .authoredPR: authored.append(contentsOf: extra.items)
            case .assignedPR: assignedPRs.append(contentsOf: extra.items)
            case .reviewRequestedPR: reviewRequested.append(contentsOf: extra.items)
            case .assignedIssue: assignedIssues.append(contentsOf: extra.items)
            case .mentioned: mentioned.append(contentsOf: extra.items)
            case .namespaceItem: namespaceItems.append(contentsOf: extra.items)
            }
        }

        return WorkspaceWorkBatch(
            authoredPRs: authored,
            assignedPRs: assignedPRs,
            reviewRequestedPRs: reviewRequested,
            assignedIssues: assignedIssues,
            mentionedItems: mentioned,
            namespaceItems: namespaceItems,
            isTruncatedBySource: truncated,
            partialErrors: partialErrors,
            rateLimitCost: data.rateLimit?.cost,
            rateLimitRemaining: data.rateLimit?.remaining
        )
    }

    private func paginateSingleAlias(
        searchQuery: String,
        alias: WorkAliasKind,
        startCursor: String,
        currentUserLogin: String,
        graphqlURL: URL,
        includeProjectStatus: Bool
    ) async throws -> (items: [TaskItem], isTruncated: Bool, partialErrors: [GitHubAPIError]) {
        var cursor: String? = startCursor
        var page = 1  // Page 1 was already fetched in the batched query.
        var collected: [TaskItem] = []
        var errors: [GitHubAPIError] = []

        while let currentCursor = cursor, page < maxGraphQLPages {
            let payload = GraphQLRequestPayload(
                query: GitHubGraphQLQueries.singleAliasPage(includeProjectStatus: includeProjectStatus),
                variables: ["searchQuery": searchQuery, "afterCursor": currentCursor]
            )
            let body = try JSONEncoder().encode(payload)
            let response = try await executor.execute(
                method: "POST",
                url: graphqlURL,
                operation: "GraphQL WorkspaceWorkPage",
                body: body,
                isIdempotentRead: true
            )
            let decoded = try JSONDecoder().decode(SingleSearchGraphQLResponseDTO.self, from: response.body)
            errors.append(contentsOf: SyncMappers.mapGraphQLErrors(decoded.errors ?? []))
            if let rl = decoded.data?.rateLimit {
                await executor.recordGraphQLRateLimit(
                    cost: rl.cost,
                    remaining: rl.remaining,
                    resetAt: SyncMappers.parseISO8601(rl.resetAt)
                )
            }
            guard let search = decoded.data?.search else {
                return (collected, true, errors)
            }
            collected.append(contentsOf: mapConnection(search, alias: alias, user: currentUserLogin))
            page += 1
            if search.pageInfo.hasNextPage, let next = search.pageInfo.endCursor {
                cursor = next
            } else {
                return (collected, false, errors)
            }
        }

        return (collected, cursor != nil, errors)
    }

    private func mapConnection(
        _ connection: SearchConnectionDTO?,
        alias: WorkAliasKind,
        user: String
    ) -> [TaskItem] {
        guard let nodes = connection?.nodes else { return [] }
        return nodes.compactMap { $0 }.compactMap { node in
            SyncMappers.mapWorkNode(node, alias: alias, currentUserLogin: user)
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
