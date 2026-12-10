package import Domain
package import Foundation

// MARK: - Lazy focused-#1 enrichment & Copilot delegation pickers

extension GitHubSyncClient {
    package func fetchFocusedTask(_ task: TaskItem, currentUserLogin: String, includeComments: Bool) async throws
        -> FocusedTaskEnrichment
    {
        assertNotMainThread()
        guard let number = task.number, task.kind == .pullRequest || task.kind == .issue else {
            return FocusedTaskEnrichment()
        }
        let isPullRequest = task.kind == .pullRequest
        let operation = isPullRequest ? "GraphQL FocusedPullRequest" : "GraphQL FocusedIssue"
        let payload = GraphQLRequestPayload(
            query: isPullRequest
                ? GitHubGraphQLQueries.focusedPullRequest(number: number, includeComments: includeComments)
                : GitHubGraphQLQueries.focusedIssue(number: number, includeComments: includeComments),
            variables: ["owner": task.repoOwner, "name": task.repoName]
        )
        let response = try await executor.execute(
            method: "POST",
            url: await executor.baseURL.appendingPathComponent("graphql"),
            operation: operation,
            body: try JSONEncoder().encode(payload),
            isIdempotentRead: true
        )
        let decoded: FocusedItemResponseDTO
        do {
            decoded = try JSONDecoder().decode(FocusedItemResponseDTO.self, from: response.body)
        } catch {
            throw GitHubAPIError.decoding(endpoint: operation, message: GitHubAPIError.describeDecodingError(error))
        }
        let errors = await recordGraphQLErrors(
            decoded.errors ?? [],
            rateLimit: decoded.data?.rateLimit,
            response: response,
            scopeOrganization: task.repoOwner
        )
        let repository = decoded.data?.repository
        guard isPullRequest ? repository?.pullRequest != nil : repository?.issue != nil else {
            if let first = errors.first {
                throw first
            }
            return FocusedTaskEnrichment()
        }

        if isPullRequest, let pr = repository?.pullRequest {
            let actors = Self.focusedActors(
                for: task,
                currentUserLogin: currentUserLogin,
                author: pr.author,
                timelineEvents: pr.timelineItems?.nodes.compactMap { $0 } ?? [],
                changesRequestedAuthors: pr.reviews?.nodes.compactMap { $0?.author } ?? [],
                body: nil
            )
            let details = FocusedPRDetails(
                headRefName: pr.headRefName,
                baseRefName: pr.baseRefName,
                headSHA: pr.headRefOid,
                mergeableState: Self.mapFocusedMergeable(mergeable: pr.mergeable, status: pr.mergeStateStatus),
                failingChecks: Self.failingCheckRuns(in: pr.commits),
                body: pr.body
            )
            return FocusedTaskEnrichment(
                actors: actors, pullRequest: details, recentComments: Self.mapComments(pr.comments))
        }
        let issue = repository?.issue
        let actors = Self.focusedActors(
            for: task,
            currentUserLogin: currentUserLogin,
            author: issue?.author,
            timelineEvents: issue?.timelineItems?.nodes.compactMap { $0 } ?? [],
            changesRequestedAuthors: [],
            body: issue?.body
        )
        return FocusedTaskEnrichment(actors: actors, recentComments: Self.mapComments(issue?.comments))
    }

    private typealias FocusedRepositoryDTO = FocusedItemResponseDTO.DataDTO.RepositoryDTO

    private static func focusedActors(
        for task: TaskItem,
        currentUserLogin: String,
        author: ActorDTO?,
        timelineEvents: [FocusedRepositoryDTO.TimelineDTO.EventDTO],
        changesRequestedAuthors: [ActorDTO],
        body: String?
    ) -> FocusedTaskActors {
        FocusedTaskActors(
            author: makeTaskActor(from: author),
            initiator: resolveInitiator(
                for: task,
                currentUserLogin: currentUserLogin,
                timelineEvents: timelineEvents,
                changesRequestedAuthors: changesRequestedAuthors
            ),
            body: body
        )
    }

    /// Check runs that failed on the head commit, in rollup order. Commit statuses aren't listed (as with REST
    /// `check-runs`).
    private static func failingCheckRuns(in commits: FocusedRepositoryDTO.CommitsDTO?) -> [CheckRunDetail] {
        let failingConclusions: Set<String> = [
            "failure", "timed_out", "cancelled", "action_required", "startup_failure",
        ]
        let contexts = commits?.nodes.compactMap { $0 }.last?.commit?.statusCheckRollup?.contexts?.nodes ?? []
        return contexts.compactMap { context in
            guard let name = context?.name, let conclusion = context?.conclusion?.lowercased(),
                failingConclusions.contains(conclusion)
            else { return nil }
            return CheckRunDetail(
                name: name,
                status: context?.status?.lowercased() ?? "completed",
                conclusion: conclusion,
                detailsURL: (context?.detailsUrl ?? context?.url).flatMap(URL.init(string:))
            )
        }
    }

    private static func mapComments(_ comments: FocusedRepositoryDTO.CommentsDTO?) -> [TaskCommentSummary] {
        (comments?.nodes ?? []).compactMap { comment in
            guard let comment, let id = comment.databaseId,
                let updatedAt = SyncMappers.parseISO8601(comment.updatedAt)
            else { return nil }
            let isBot = comment.author?.typeName == "Bot"
            var login = comment.author?.login ?? "unknown"
            // GraphQL drops the `[bot]` suffix REST and github.com show (e.g. `dependabot` vs `dependabot[bot]`).
            if isBot, !login.hasSuffix("[bot]") {
                login += "[bot]"
            }
            return TaskCommentSummary(
                id: id,
                authorLogin: login,
                authorAvatarURL: comment.author?.avatarUrl.flatMap(URL.init(string:)),
                isAuthorBot: isBot || login.hasSuffix("[bot]"),
                body: comment.body ?? "",
                updatedAt: updatedAt,
                url: comment.url.flatMap(URL.init(string:))
            )
        }
    }

    /// Mirrors REST `mergeable` / `mergeable_state`: `mergeable: null` is GraphQL `UNKNOWN`, and states that don't
    /// block merging (`UNSTABLE`, `HAS_HOOKS`, `DRAFT`) count as clean.
    static func mapFocusedMergeable(mergeable: String?, status: String?) -> SignalAvailability<MergeableState> {
        let mergeable = mergeable?.uppercased()
        let status = status?.uppercased()
        if mergeable == "CONFLICTING" || status == "DIRTY" {
            return .known(.conflicting)
        }
        switch status {
        case "CLEAN": return .known(.clean)
        case "BEHIND": return .known(.behind)
        case "BLOCKED": return .known(.blocked)
        case "UNKNOWN", nil:
            return mergeable == "MERGEABLE" ? .known(.clean) : .unknown(reason: "computing")
        default:
            return .known(.clean)
        }
    }

    package func fetchAvatarData(url: URL) async throws -> Data {
        assertNotMainThread()
        return try await executor.fetchPublicImageData(url: url)
    }

    private static func makeTaskActor(from dto: ActorDTO?) -> TaskActor? {
        guard let login = dto?.login, !login.isEmpty else { return nil }
        return TaskActor(login: login, avatarURL: dto?.avatarUrl.flatMap(URL.init(string:)))
    }

    private static func resolveInitiator(
        for task: TaskItem,
        currentUserLogin: String,
        timelineEvents: [FocusedRepositoryDTO.TimelineDTO.EventDTO],
        changesRequestedAuthors: [ActorDTO]
    ) -> TaskInitiator? {
        let teamSlugs: Set<String> = Set(
            task.sources.compactMap { source in
                if case .reviewRequestedViaTeam(let slug) = source {
                    return slug.lowercased()
                }
                return nil
            }
        )

        var latestReviewRequester: TaskActor?
        var latestAssigner: TaskActor?
        for event in timelineEvents {
            guard let actor = makeTaskActor(from: event.actor) else { continue }
            if event.typeName == "ReviewRequestedEvent", let reviewer = event.requestedReviewer {
                let matchesDirectUser =
                    reviewer.typeName == "User"
                    && reviewer.login?.caseInsensitiveCompare(currentUserLogin) == .orderedSame
                let matchesTeam =
                    reviewer.typeName == "Team"
                    && reviewer.slug.map { teamSlugs.contains($0.lowercased()) } == true
                if matchesDirectUser || matchesTeam {
                    latestReviewRequester = actor
                }
            } else if event.typeName == "AssignedEvent",
                event.assignee?.login?.caseInsensitiveCompare(currentUserLogin) == .orderedSame
            {
                latestAssigner = actor
            }
        }

        let latestChangesRequester = changesRequestedAuthors.compactMap(makeTaskActor).last
        let hasReviewRequest = task.sources.contains { source in
            switch source {
            case .reviewRequestedDirectly, .reviewRequestedViaTeam: true
            default: false
            }
        }
        let hasChangesRequested = task.prHealth?.reviewDecision == .known(.changesRequested)
        let isAssigned = task.sources.contains(.assignedIssue) || task.sources.contains(.assignedPR)

        if hasReviewRequest, let requester = latestReviewRequester {
            return TaskInitiator(role: .reviewRequested, actor: requester)
        }
        if hasChangesRequested, let reviewer = latestChangesRequester {
            return TaskInitiator(role: .changesRequested, actor: reviewer)
        }
        if isAssigned, let assigner = latestAssigner {
            return TaskInitiator(role: .assigned, actor: assigner)
        }
        if let requester = latestReviewRequester {
            return TaskInitiator(role: .reviewRequested, actor: requester)
        }
        if let assigner = latestAssigner {
            return TaskInitiator(role: .assigned, actor: assigner)
        }
        return nil
    }

    package func fetchPullRequestMergeOptions(owner: String, repo: String, number: Int) async throws
        -> PullRequestMergeOptions
    {
        assertNotMainThread()
        let payload = GraphQLRequestPayload(
            query: GitHubGraphQLQueries.pullRequestMergeOptions(number: number),
            variables: ["owner": owner, "name": repo]
        )
        let response = try await executor.execute(
            method: "POST",
            url: await executor.baseURL.appendingPathComponent("graphql"),
            operation: "GraphQL PullRequestMergeOptions",
            body: try JSONEncoder().encode(payload),
            isIdempotentRead: true
        )
        let decoded: PullRequestMergeOptionsResponseDTO
        do {
            decoded = try JSONDecoder().decode(PullRequestMergeOptionsResponseDTO.self, from: response.body)
        } catch {
            throw GitHubAPIError.decoding(
                endpoint: "GraphQL PullRequestMergeOptions",
                message: GitHubAPIError.describeDecodingError(error)
            )
        }
        guard let repository = decoded.data?.repository, let pullRequest = repository.pullRequest else {
            if let first = SyncMappers.mapGraphQLErrors(decoded.errors ?? []).first {
                throw first
            }
            throw GitHubAPIError.notFound(path: "repos/\(owner)/\(repo)/pulls/\(number)")
        }

        let allowed: [MergeMethod] = [
            repository.mergeCommitAllowed ? .merge : nil,
            repository.squashMergeAllowed ? .squash : nil,
            repository.rebaseMergeAllowed ? .rebase : nil,
        ].compactMap { $0 }
        guard let fallback = allowed.first else {
            throw GitHubAPIError.validationFailed(
                message: "\(owner)/\(repo) doesn't allow any merge method", details: [])
        }
        let viewerDefault: MergeMethod? =
            switch repository.viewerDefaultMergeMethod?.uppercased() {
            case "MERGE": .merge
            case "SQUASH": .squash
            case "REBASE": .rebase
            default: nil
            }
        return PullRequestMergeOptions(
            allowedMethods: allowed,
            defaultMethod: viewerDefault.flatMap { allowed.contains($0) ? $0 : nil } ?? fallback,
            headSHA: pullRequest.headRefOid
        )
    }

    package func fetchPullRequestPendingWorkflows(owner: String, repo: String, number: Int) async throws
        -> PullRequestPendingWorkflows
    {
        assertNotMainThread()
        let payload = GraphQLRequestPayload(
            query: GitHubGraphQLQueries.pullRequestPendingWorkflows(number: number),
            variables: ["owner": owner, "name": repo]
        )
        let response = try await executor.execute(
            method: "POST",
            url: await executor.baseURL.appendingPathComponent("graphql"),
            operation: "GraphQL PullRequestPendingWorkflows",
            body: try JSONEncoder().encode(payload),
            isIdempotentRead: true
        )
        let decoded: PullRequestPendingWorkflowsResponseDTO
        do {
            decoded = try JSONDecoder().decode(PullRequestPendingWorkflowsResponseDTO.self, from: response.body)
        } catch {
            throw GitHubAPIError.decoding(
                endpoint: "GraphQL PullRequestPendingWorkflows",
                message: GitHubAPIError.describeDecodingError(error)
            )
        }
        guard let pullRequest = decoded.data?.repository?.pullRequest else {
            if let first = SyncMappers.mapGraphQLErrors(decoded.errors ?? []).first {
                throw first
            }
            throw GitHubAPIError.notFound(path: "repos/\(owner)/\(repo)/pulls/\(number)")
        }
        let latestCommit = pullRequest.commits?.nodes.compactMap { $0 }.last?.commit
        return PullRequestPendingWorkflows(
            isCrossRepository: pullRequest.isCrossRepository,
            headSHA: pullRequest.headRefOid,
            runIDs: SyncMappers.pendingWorkflowRunIDs(from: latestCommit?.checkSuites)
        )
    }

    package func fetchRepoCopilotCapability(owner: String, repo: String) async throws -> RepoCapability {
        assertNotMainThread()
        let payload = GraphQLRequestPayload(
            query: GitHubGraphQLQueries.repoCopilotCapability,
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
            throw GitHubAPIError.decoding(
                endpoint: "GraphQL RepoCopilotCapability", message: error.localizedDescription)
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

    package func fetchWorkspaceRepositories(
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

    package func fetchRepoBranches(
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
}
