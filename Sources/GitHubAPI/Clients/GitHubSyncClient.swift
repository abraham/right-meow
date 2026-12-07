public import Foundation
public import Domain

/// Implements scoped GitHub workspace reads:
/// 1. Batched 5-alias GraphQL work query (`user:<login>` / `org:<org>`) with inline `PRHealth`
/// 2. Conditional REST `GET /notifications` (`If-Modified-Since` / `304` + `X-Poll-Interval`)
/// 3. REST `GET /agents/tasks` for Copilot cloud agent sessions
public actor GitHubSyncClient: GitHubSyncProviding {
    private let executor: GitHubRequestExecutor
    private let maxGraphQLPages: Int
    private let maxRESTPages: Int
    private let now: @Sendable () -> Date

    public init(
        executor: GitHubRequestExecutor,
        maxGraphQLPages: Int = 3,
        maxRESTPages: Int = 5,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.executor = executor
        self.maxGraphQLPages = maxGraphQLPages
        self.maxRESTPages = maxRESTPages
        self.now = now
    }

    // MARK: - 1. Batched 5-Alias GraphQL Work Query

    public func fetchWorkspaceWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkspaceWorkBatch {
        assertNotMainThread()
        let qualifier = Self.scopeSearchQualifier(for: scope)
        let queries: [String: String] = [
            "authoredPRsQuery": "is:pr is:open archived:false author:@me \(qualifier) sort:updated-desc",
            "assignedPRsQuery": "is:pr is:open archived:false assignee:@me \(qualifier) sort:updated-desc",
            "reviewRequestedPRsQuery": "is:pr is:open archived:false review-requested:@me \(qualifier) sort:updated-desc",
            "assignedIssuesQuery": "is:issue is:open archived:false assignee:@me \(qualifier) sort:updated-desc",
            "mentionedItemsQuery": "is:open archived:false mentions:@me \(qualifier) sort:updated-desc",
        ]

        let payload = GraphQLRequestPayload(query: Self.batchedWorkspaceWorkQuery, variables: queries)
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

        var truncated: [String: Bool] = [:]

        // Follow cursor pagination only for aliases that reported hasNextPage == true (up to maxGraphQLPages).
        let followUps: [(key: String, query: String, alias: WorkAliasKind, connection: SearchConnectionDTO?)] = [
            ("authored_pr", queries["authoredPRsQuery"]!, .authoredPR, data.authoredPRs),
            ("assigned_pr", queries["assignedPRsQuery"]!, .assignedPR, data.assignedPRs),
            ("review_requested", queries["reviewRequestedPRsQuery"]!, .reviewRequestedPR, data.reviewRequestedPRs),
            ("assigned_issue", queries["assignedIssuesQuery"]!, .assignedIssue, data.assignedIssues),
            ("mention", queries["mentionedItemsQuery"]!, .mentioned, data.mentionedItems),
        ]

        for entry in followUps {
            guard let conn = entry.connection, conn.pageInfo.hasNextPage, let cursor = conn.pageInfo.endCursor else {
                truncated[entry.key] = false
                continue
            }
            let extra = try await paginateSingleAlias(
                searchQuery: entry.query,
                alias: entry.alias,
                startCursor: cursor,
                currentUserLogin: currentUserLogin,
                graphqlURL: graphqlURL
            )
            truncated[entry.key] = extra.isTruncated
            partialErrors.append(contentsOf: extra.partialErrors)
            switch entry.alias {
            case .authoredPR: authored.append(contentsOf: extra.items)
            case .assignedPR: assignedPRs.append(contentsOf: extra.items)
            case .reviewRequestedPR: reviewRequested.append(contentsOf: extra.items)
            case .assignedIssue: assignedIssues.append(contentsOf: extra.items)
            case .mentioned: mentioned.append(contentsOf: extra.items)
            }
        }

        return WorkspaceWorkBatch(
            authoredPRs: authored,
            assignedPRs: assignedPRs,
            reviewRequestedPRs: reviewRequested,
            assignedIssues: assignedIssues,
            mentionedItems: mentioned,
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
        graphqlURL: URL
    ) async throws -> (items: [TaskItem], isTruncated: Bool, partialErrors: [GitHubAPIError]) {
        var cursor: String? = startCursor
        var page = 1 // Page 1 was already fetched in the batched query.
        var collected: [TaskItem] = []
        var errors: [GitHubAPIError] = []

        while let currentCursor = cursor, page < maxGraphQLPages {
            let payload = GraphQLRequestPayload(
                query: Self.singleAliasPageQuery,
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

    // MARK: - 2. Conditional REST GET /notifications

    public func fetchNotifications(
        validator: HTTPValidator?
    ) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> {
        assertNotMainThread()
        var components = URLComponents(
            url: await executor.baseURL.appendingPathComponent("notifications"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "all", value: "false"),
            URLQueryItem(name: "participating", value: "false"),
            URLQueryItem(name: "per_page", value: "50"),
        ]
        var nextURL = components.url

        var firstPageHeaders: [String: String] = [:]
        if let lastMod = validator?.lastModified {
            firstPageHeaders["If-Modified-Since"] = lastMod
        }
        if let etag = validator?.etag {
            firstPageHeaders["If-None-Match"] = etag
        }

        var items: [TaskItem] = []
        var pagesFetched = 0
        var updatedValidator: HTTPValidator?
        let currentDate = now()

        while let url = nextURL, pagesFetched < maxRESTPages {
            let headers = pagesFetched == 0 ? firstPageHeaders : [:]
            let response = try await executor.execute(
                method: "GET",
                url: url,
                operation: "GET /notifications",
                additionalHeaders: headers,
                isIdempotentRead: true
            )

            if pagesFetched == 0 && response.statusCode == 304 {
                return .notModified
            }

            if pagesFetched == 0 {
                let etag = GitHubRequestExecutor.headerValue("ETag", in: response.headers)
                let lastModified = GitHubRequestExecutor.headerValue("Last-Modified", in: response.headers)
                let rawPoll = GitHubRequestExecutor.headerValue("X-Poll-Interval", in: response.headers).flatMap(Int.init)
                let pollSeconds = max(rawPoll ?? 60, 60)
                updatedValidator = HTTPValidator(
                    cacheKey: validator?.cacheKey ?? "global|notifications",
                    etag: etag,
                    lastModified: lastModified,
                    pollIntervalSeconds: pollSeconds,
                    fetchedAt: currentDate,
                    nextEligibleAt: currentDate.addingTimeInterval(TimeInterval(pollSeconds))
                )
            }

            let dtos: [NotificationDTO]
            do {
                dtos = try JSONDecoder().decode([NotificationDTO].self, from: response.body)
            } catch {
                throw GitHubAPIError.decoding(
                    endpoint: "GET /notifications",
                    message: GitHubAPIError.describeDecodingError(error)
                )
            }
            items.append(contentsOf: dtos.compactMap(SyncMappers.mapNotification))
            pagesFetched += 1
            nextURL = LinkPagination.nextURL(from: GitHubRequestExecutor.headerValue("Link", in: response.headers))
        }

        return .modified(
            PaginatedItems(items: items, pagesFetched: pagesFetched, isTruncated: nextURL != nil),
            validator: updatedValidator
        )
    }

    // MARK: - 3. REST GET /agents/tasks (Copilot Cloud Agent Sessions)

    public func fetchCopilotTasks(
        scope: WorkspaceScope,
        validator: HTTPValidator?
    ) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> {
        assertNotMainThread()
        let url = await executor.baseURL.appendingPathComponent("agents/tasks")
        var headers: [String: String] = [:]
        if let etag = validator?.etag {
            headers["If-None-Match"] = etag
        }

        let response = try await executor.execute(
            method: "GET",
            url: url,
            operation: "GET /agents/tasks",
            additionalHeaders: headers,
            isIdempotentRead: true
        )

        if response.statusCode == 304 {
            return .notModified
        }

        let decoder = JSONDecoder()
        let rawTasks: [CopilotTaskDTO]
        let firstNonWhitespace = response.body.first { byte in
            byte != 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D
        }
        do {
            if firstNonWhitespace == UInt8(ascii: "[") {
                rawTasks = try decoder.decode([CopilotTaskDTO].self, from: response.body)
            } else {
                rawTasks = try decoder.decode(CopilotTasksEnvelopeDTO.self, from: response.body).tasks
            }
        } catch {
            throw GitHubAPIError.decoding(
                endpoint: "GET /agents/tasks",
                message: GitHubAPIError.describeDecodingError(error)
            )
        }

        let mapped = rawTasks.compactMap { SyncMappers.mapCopilotTask($0, scope: scope) }
        let hasActiveSession = mapped.contains { $0.copilotState == .queued || $0.copilotState == .inProgress }
        let ttl: TimeInterval = hasActiveSession ? 15 : 30
        let currentDate = now()
        let etag = GitHubRequestExecutor.headerValue("ETag", in: response.headers)
        let newValidator = HTTPValidator(
            cacheKey: validator?.cacheKey ?? "\(scope.scopeKey)|copilot_tasks",
            etag: etag,
            lastModified: GitHubRequestExecutor.headerValue("Last-Modified", in: response.headers),
            pollIntervalSeconds: Int(ttl),
            fetchedAt: currentDate,
            nextEligibleAt: currentDate.addingTimeInterval(ttl)
        )

        return .modified(
            PaginatedItems(items: mapped, pagesFetched: 1, isTruncated: false),
            validator: newValidator
        )
    }

    // MARK: - 4. Lazy Focused-#1 Enrichment & Copilot Delegation Pickers

    public func fetchFocusedPRDetails(
        owner: String,
        repo: String,
        number: Int,
        headSHA: String?
    ) async throws -> FocusedPRDetails {
        assertNotMainThread()
        let baseURL = await executor.baseURL

        var resolvedSHA = headSHA
        var headRefName: String?
        var baseRefName: String?
        var mergeableState: SignalAvailability<MergeableState> = .unknown(reason: "unavailable")
        var body: String?

        if resolvedSHA == nil {
            let prURL = baseURL.appendingPathComponent("repos/\(owner)/\(repo)/pulls/\(number)")
            let prResponse = try await executor.execute(
                method: "GET",
                url: prURL,
                operation: "GET /repos/\(owner)/\(repo)/pulls/\(number)",
                isIdempotentRead: true
            )
            let prDTO: PullRequestDetailDTO
            do {
                prDTO = try JSONDecoder().decode(PullRequestDetailDTO.self, from: prResponse.body)
            } catch {
                throw GitHubAPIError.decoding(
                    endpoint: "GET /repos/\(owner)/\(repo)/pulls/\(number)",
                    message: error.localizedDescription
                )
            }
            resolvedSHA = prDTO.head.sha
            headRefName = prDTO.head.ref
            baseRefName = prDTO.base.ref
            body = prDTO.body
            mergeableState = Self.mapRESTMergeable(mergeable: prDTO.mergeable, state: prDTO.mergeableState)
        }

        let finalSHA = resolvedSHA
        async let commentsTask = fetchRecentComments(owner: owner, repo: repo, number: number)
        async let checksTask: [CheckRunDetail] = {
            guard let sha = finalSHA, !sha.isEmpty else { return [] }
            return try await self.fetchFailingCheckRuns(owner: owner, repo: repo, headSHA: sha)
        }()

        let (comments, failingChecks) = try await (commentsTask, checksTask)
        return FocusedPRDetails(
            headRefName: headRefName,
            baseRefName: baseRefName,
            headSHA: finalSHA,
            mergeableState: mergeableState,
            failingChecks: failingChecks,
            recentComments: comments,
            body: body
        )
    }

    private func fetchFailingCheckRuns(owner: String, repo: String, headSHA: String) async throws -> [CheckRunDetail] {
        var components = URLComponents(
            url: await executor.baseURL.appendingPathComponent("repos/\(owner)/\(repo)/commits/\(headSHA)/check-runs"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [URLQueryItem(name: "per_page", value: "30")]
        let response = try await executor.execute(
            method: "GET",
            url: components.url!,
            operation: "GET /repos/\(owner)/\(repo)/commits/check-runs",
            isIdempotentRead: true
        )

        let dto: CheckRunsResponseDTO
        do {
            dto = try JSONDecoder().decode(CheckRunsResponseDTO.self, from: response.body)
        } catch {
            throw GitHubAPIError.decoding(endpoint: "GET check-runs", message: error.localizedDescription)
        }

        let failingConclusions: Set<String> = ["failure", "timed_out", "cancelled", "action_required", "startup_failure"]
        return dto.checkRuns.compactMap { run in
            guard let conclusion = run.conclusion?.lowercased(), failingConclusions.contains(conclusion) else {
                return nil
            }
            let url = (run.detailsURL ?? run.htmlURL).flatMap(URL.init(string:))
            return CheckRunDetail(name: run.name, status: run.status, conclusion: run.conclusion, detailsURL: url)
        }
    }

    public func fetchRecentComments(owner: String, repo: String, number: Int) async throws -> [TaskCommentSummary] {
        assertNotMainThread()
        var components = URLComponents(
            url: await executor.baseURL.appendingPathComponent("repos/\(owner)/\(repo)/issues/\(number)/comments"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "per_page", value: "10"),
            URLQueryItem(name: "sort", value: "updated"),
            URLQueryItem(name: "direction", value: "desc"),
        ]

        let response = try await executor.execute(
            method: "GET",
            url: components.url!,
            operation: "GET /repos/\(owner)/\(repo)/issues/\(number)/comments",
            isIdempotentRead: true
        )
        let dtos: [IssueCommentDTO]
        do {
            dtos = try JSONDecoder().decode([IssueCommentDTO].self, from: response.body)
        } catch {
            throw GitHubAPIError.decoding(endpoint: "GET issue comments", message: error.localizedDescription)
        }

        return dtos.compactMap { comment in
            guard let updatedAt = SyncMappers.parseISO8601(comment.updatedAt) else { return nil }
            let login = comment.user?.login ?? "unknown"
            let isBot = (comment.user?.type?.lowercased() == "bot") || login.hasSuffix("[bot]")
            return TaskCommentSummary(
                id: comment.id,
                authorLogin: login,
                isAuthorBot: isBot,
                body: comment.body ?? "",
                updatedAt: updatedAt,
                url: comment.htmlURL.flatMap(URL.init(string:))
            )
        }
    }

    public func fetchRepoCopilotCapability(owner: String, repo: String) async throws -> RepoCapability {
        assertNotMainThread()
        let payload = GraphQLRequestPayload(
            query: Self.repoCopilotCapabilityQuery,
            variables: ["owner": owner, "name": repo]
        )
        let body = try JSONEncoder().encode(payload)
        let graphqlURL = await executor.baseURL.appendingPathComponent("graphql")

        let response = try await executor.execute(
            method: "POST",
            url: graphqlURL,
            operation: "GraphQL RepoCopilotCapability",
            body: body,
            isIdempotentRead: true
        )

        let decoded: RepoCopilotCapabilityGraphQLResponseDTO
        do {
            decoded = try JSONDecoder().decode(RepoCopilotCapabilityGraphQLResponseDTO.self, from: response.body)
        } catch {
            throw GitHubAPIError.decoding(endpoint: "GraphQL RepoCopilotCapability", message: error.localizedDescription)
        }

        if decoded.data?.repository == nil, let errors = decoded.errors, !errors.isEmpty {
            let mapped = SyncMappers.mapGraphQLErrors(errors)
            if let first = mapped.first {
                throw first
            }
        }

        let repoData = decoded.data?.repository
        let actors = repoData?.suggestedActors?.nodes.compactMap { $0 } ?? []
        let copilotActor = actors.first { actor in
            guard let login = actor.login else { return false }
            return login.caseInsensitiveCompare("copilot-swe-agent") == .orderedSame
                || login.caseInsensitiveCompare("copilot-swe-agent[bot]") == .orderedSame
        }

        let customAgents = Self.parseCustomAgentSlugs(from: repoData?.customAgentsTree?.entries ?? [])
        return RepoCapability(
            repoFullName: "\(owner)/\(repo)".lowercased(),
            copilotAvailable: copilotActor != nil,
            copilotBotGlobalID: copilotActor?.id,
            defaultBranch: repoData?.defaultBranchRef?.name,
            customAgents: customAgents,
            branches: []
        )
    }

    public func fetchWorkspaceRepositories(
        scope: WorkspaceScope,
        validator: HTTPValidator?
    ) async throws -> ConditionalResponse<[RepositorySummary]> {
        assertNotMainThread()
        let baseURL = await executor.baseURL
        let path: String
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "sort", value: "pushed"),
            URLQueryItem(name: "per_page", value: "50"),
        ]
        switch scope {
        case .personal:
            path = "user/repos"
            queryItems.insert(URLQueryItem(name: "affiliation", value: "owner"), at: 0)
        case .organization(let login):
            path = "orgs/\(login)/repos"
        }

        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = queryItems

        var headers: [String: String] = [:]
        if let etag = validator?.etag { headers["If-None-Match"] = etag }
        if let lastMod = validator?.lastModified { headers["If-Modified-Since"] = lastMod }

        let response = try await executor.execute(
            method: "GET",
            url: components.url!,
            operation: "GET /\(path)",
            additionalHeaders: headers,
            isIdempotentRead: true
        )
        if response.statusCode == 304 {
            return .notModified
        }

        let dtos: [RepositorySummaryDTO]
        do {
            dtos = try JSONDecoder().decode([RepositorySummaryDTO].self, from: response.body)
        } catch {
            throw GitHubAPIError.decoding(endpoint: "GET /\(path)", message: error.localizedDescription)
        }

        let repos = dtos.compactMap { dto -> RepositorySummary? in
            guard dto.archived != true else { return nil }
            return RepositorySummary(
                owner: dto.owner.login,
                name: dto.name,
                defaultBranch: dto.defaultBranch,
                isPrivate: dto.isPrivate,
                pushedAt: SyncMappers.parseISO8601(dto.pushedAt)
            )
        }
        let currentDate = now()
        let newValidator = HTTPValidator(
            cacheKey: validator?.cacheKey ?? "\(scope.scopeKey)|workspace_repos",
            etag: GitHubRequestExecutor.headerValue("ETag", in: response.headers),
            lastModified: GitHubRequestExecutor.headerValue("Last-Modified", in: response.headers),
            pollIntervalSeconds: 3600,
            fetchedAt: currentDate,
            nextEligibleAt: currentDate.addingTimeInterval(3600)
        )
        return .modified(repos, validator: newValidator)
    }

    public func fetchRepoBranches(
        owner: String,
        repo: String,
        validator: HTTPValidator?
    ) async throws -> ConditionalResponse<[String]> {
        assertNotMainThread()
        let path = "repos/\(owner)/\(repo)/branches"
        var components = URLComponents(
            url: await executor.baseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [URLQueryItem(name: "per_page", value: "50")]

        var headers: [String: String] = [:]
        if let etag = validator?.etag { headers["If-None-Match"] = etag }
        if let lastMod = validator?.lastModified { headers["If-Modified-Since"] = lastMod }

        let response = try await executor.execute(
            method: "GET",
            url: components.url!,
            operation: "GET /\(path)",
            additionalHeaders: headers,
            isIdempotentRead: true
        )
        if response.statusCode == 304 {
            return .notModified
        }

        let dtos: [BranchSummaryDTO]
        do {
            dtos = try JSONDecoder().decode([BranchSummaryDTO].self, from: response.body)
        } catch {
            throw GitHubAPIError.decoding(endpoint: "GET /\(path)", message: error.localizedDescription)
        }

        let currentDate = now()
        let newValidator = HTTPValidator(
            cacheKey: validator?.cacheKey ?? "repo:\(owner.lowercased())/\(repo.lowercased())|branches",
            etag: GitHubRequestExecutor.headerValue("ETag", in: response.headers),
            lastModified: GitHubRequestExecutor.headerValue("Last-Modified", in: response.headers),
            pollIntervalSeconds: 900,
            fetchedAt: currentDate,
            nextEligibleAt: currentDate.addingTimeInterval(900)
        )
        return .modified(dtos.map(\.name), validator: newValidator)
    }

    private static func mapRESTMergeable(mergeable: Bool?, state: String?) -> SignalAvailability<MergeableState> {
        if mergeable == false || state?.lowercased() == "dirty" {
            return .known(.conflicting)
        }
        switch state?.lowercased() {
        case "clean": return .known(.clean)
        case "behind": return .known(.behind)
        case "blocked": return .known(.blocked)
        case "unknown", nil:
            return mergeable == nil ? .unknown(reason: "computing") : .known(.clean)
        default:
            return .known(.clean)
        }
    }

    private static func parseCustomAgentSlugs(
        from entries: [RepoCopilotCapabilityGraphQLResponseDTO.DataDTO.RepositoryDTO.CustomAgentsTreeDTO.EntryDTO]
    ) -> [String] {
        var slugs = Set<String>()
        for entry in entries {
            let name = entry.name
            let lower = name.lowercased()
            if lower.hasSuffix(".agent.md") {
                let stem = String(name.dropLast(".agent.md".count))
                if !stem.isEmpty { slugs.insert(stem) }
            } else if lower.hasSuffix(".md") {
                let stem = String(name.dropLast(".md".count))
                if !stem.isEmpty { slugs.insert(stem) }
            }
        }
        return slugs.sorted()
    }

    // MARK: - GraphQL Query Definitions

    static func scopeSearchQualifier(for scope: WorkspaceScope) -> String {
        switch scope {
        case .personal(let ownerLogin):
            "user:\(ownerLogin)"
        case .organization(let login):
            "org:\(login)"
        }
    }

    private static let workNodeFragment = """
        fragment WorkNodeFields on SearchResultItem {
          __typename
          ... on PullRequest {
            number
            title
            url
            state
            isDraft
            updatedAt
            additions
            deletions
            repository { name isArchived owner { login } }
            author { login __typename }
            mergeable
            mergeStateStatus
            reviewDecision
            reviewRequests(first: 20) {
              nodes {
                requestedReviewer {
                  __typename
                  ... on User { login }
                  ... on Team { slug }
                }
              }
            }
            commits(last: 1) {
              nodes {
                commit {
                  statusCheckRollup {
                    state
                    contexts(first: 50) {
                      nodes {
                        __typename
                        ... on CheckRun { conclusion status }
                        ... on StatusContext { state }
                      }
                    }
                  }
                }
              }
            }
            reviewThreads(first: 20) {
              nodes { isResolved }
            }
            comments(last: 1) {
              nodes { author { login __typename } updatedAt }
            }
          }
          ... on Issue {
            number
            title
            url
            state
            updatedAt
            repository { name isArchived owner { login } }
            author { login __typename }
            comments(last: 1) {
              nodes { author { login __typename } updatedAt }
            }
          }
        }
        """

    private static let batchedWorkspaceWorkQuery = """
        query WorkspaceWorkQuery(
          $authoredPRsQuery: String!,
          $assignedPRsQuery: String!,
          $reviewRequestedPRsQuery: String!,
          $assignedIssuesQuery: String!,
          $mentionedItemsQuery: String!
        ) {
          rateLimit { cost remaining resetAt }
          authoredPRs: search(query: $authoredPRsQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
          assignedPRs: search(query: $assignedPRsQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
          reviewRequestedPRs: search(query: $reviewRequestedPRsQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
          assignedIssues: search(query: $assignedIssuesQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
          mentionedItems: search(query: $mentionedItemsQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
        }
        \(workNodeFragment)
        """

    private static let singleAliasPageQuery = """
        query WorkspaceWorkPage($searchQuery: String!, $afterCursor: String!) {
          rateLimit { cost remaining resetAt }
          search(query: $searchQuery, type: ISSUE, first: 50, after: $afterCursor) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
        }
        \(workNodeFragment)
        """

    private static let repoCopilotCapabilityQuery = """
        query RepoCopilotCapability($owner: String!, $name: String!) {
          repository(owner: $owner, name: $name) {
            id
            defaultBranchRef { name }
            suggestedActors(capabilities: [CAN_BE_ASSIGNED], first: 100) {
              nodes {
                login
                __typename
                ... on Bot { id }
              }
            }
            customAgentsTree: object(expression: "HEAD:.github/agents") {
              ... on Tree {
                entries { name }
              }
            }
          }
        }
        """
}
