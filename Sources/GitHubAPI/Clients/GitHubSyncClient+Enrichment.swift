package import Domain
import Foundation

// MARK: - Lazy focused-#1 enrichment & Copilot delegation pickers

extension GitHubSyncClient {
    package func fetchFocusedPRDetails(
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

        let failingConclusions: Set<String> = [
            "failure", "timed_out", "cancelled", "action_required", "startup_failure",
        ]
        return dto.checkRuns.compactMap { run in
            guard let conclusion = run.conclusion?.lowercased(), failingConclusions.contains(conclusion) else {
                return nil
            }
            let url = (run.detailsURL ?? run.htmlURL).flatMap(URL.init(string:))
            return CheckRunDetail(name: run.name, status: run.status, conclusion: run.conclusion, detailsURL: url)
        }
    }

    package func fetchRecentComments(owner: String, repo: String, number: Int) async throws -> [TaskCommentSummary] {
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
}
