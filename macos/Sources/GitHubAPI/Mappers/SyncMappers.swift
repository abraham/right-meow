import Domain
import Foundation

extension WorkSearchSlice {
    /// GraphQL alias for this search, matching `WorkspaceWorkGraphQLResponseDTO.DataDTO`.
    var graphQLField: String {
        switch self {
        case .authoredPR: "authoredPRs"
        case .assignedPR: "assignedPRs"
        case .reviewRequested: "reviewRequestedPRs"
        case .assignedIssue: "assignedIssues"
        case .mention: "mentionedItems"
        case .ownedRepo: "namespaceItems"
        }
    }
}

enum SyncMappers {
    static func parseISO8601(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: string)
    }

    static func mapGraphQLErrors(
        _ errors: [GraphQLResponseErrorDTO],
        rateLimitResetAt: Date? = nil,
        ssoOrganization: String? = nil,
        ssoAuthorizationURL: URL? = nil
    ) -> [GitHubAPIError] {
        guard !errors.isEmpty else { return [] }
        var mapped: [GitHubAPIError] = []
        var generic: [GraphQLErrorItem] = []

        for err in errors {
            let lower = err.message.lowercased()
            if err.type == "FORBIDDEN" && (lower.contains("saml") || lower.contains("sso")) {
                mapped.append(
                    .ssoRequired(organization: ssoOrganization, authorizationURL: ssoAuthorizationURL))
            } else if err.type == "RATE_LIMITED" || lower.contains("rate limit") {
                mapped.append(
                    .rateLimited(
                        resource: "graphql",
                        resetAt: rateLimitResetAt,
                        isSecondary: lower.contains("secondary")
                    )
                )
            } else {
                generic.append(GraphQLErrorItem(type: err.type, message: err.message))
            }
        }
        if !generic.isEmpty {
            mapped.append(.graphQLErrors(generic))
        }
        return mapped
    }

    static func mapPullRequestNode(
        _ node: WorkNodeDTO,
        currentUserLogin: String
    ) -> TaskItem? {
        mapWorkNode(node, slice: nil, currentUserLogin: currentUserLogin)
    }

    /// Maps a search or `nodes(ids:)` node. Hydration batches may omit content fields (title, URL, activity); the
    /// fallbacks only fill required properties, and storage writes just the tiers that were fetched.
    static func mapWorkNode(
        _ node: WorkNodeDTO,
        slice: WorkSearchSlice?,
        currentUserLogin: String
    ) -> TaskItem? {
        guard let repo = node.repository,
            repo.isArchived != true,
            let number = node.number,
            let updatedAt = parseISO8601(node.updatedAt)
        else {
            return nil
        }

        let isPR = node.typeName.map { $0 == "PullRequest" } ?? (slice == nil)
        let kind: TaskKind = isPR ? .pullRequest : .issue
        let ownerLower = repo.owner.login.lowercased()
        let repoLower = repo.name.lowercased()
        let canonicalID = TaskCanonicalID("\(isPR ? "pr" : "issue"):\(ownerLower)/\(repoLower)#\(number)")
        let title = node.title ?? ""
        guard
            let url = node.url.flatMap(URL.init(string:))
                ?? URL(
                    string: "https://github.com/\(repo.owner.login)/\(repo.name)/\(isPR ? "pull" : "issues")/\(number)")
        else {
            return nil
        }

        let authorLogin = node.author?.login ?? "unknown"
        let authorAvatarURL = node.author?.avatarUrl.flatMap(URL.init(string:))
        let isAuthorBot = (node.author?.typeName == "Bot") || authorLogin.hasSuffix("[bot]")
        let isOpen = (node.state?.uppercased() ?? "OPEN") == "OPEN"

        let (lastHumanActivityAt, lastActivityByCurrentUser) = resolveLatestActivity(
            node: node,
            authorLogin: authorLogin,
            isAuthorBot: isAuthorBot,
            updatedAt: updatedAt,
            currentUserLogin: currentUserLogin
        )

        let sources: Set<TaskSource> =
            slice.map { self.sources(for: $0, node: node, currentUserLogin: currentUserLogin) } ?? []

        let prHealth: PRHealth? = isPR ? mapPRHealth(from: node) : nil
        let issueMetadata: IssueMetadata? = isPR ? nil : mapIssueMetadata(from: node)
        let workflow = WorkflowMetadata(
            labels: node.labels?.nodes.compactMap { $0?.name } ?? [],
            projectStatuses: node.projectItems?.nodes.compactMap { $0?.status?.name } ?? []
        )

        return TaskItem(
            canonicalID: canonicalID,
            repoOwner: repo.owner.login,
            repoName: repo.name,
            kind: kind,
            number: number,
            title: title,
            url: url,
            authorLogin: authorLogin,
            authorAvatarURL: authorAvatarURL,
            isAuthorBot: isAuthorBot,
            sources: sources,
            isOpen: isOpen,
            updatedAt: updatedAt,
            lastHumanActivityAt: lastHumanActivityAt,
            lastActivityByCurrentUser: lastActivityByCurrentUser,
            prHealth: prHealth,
            issueMetadata: issueMetadata,
            workflow: workflow
        )
    }

    /// Maps a discovery (identity-only) node with the sources its search contributes.
    static func mapDiscoveredNode(
        _ node: WorkNodeDTO,
        slice: WorkSearchSlice,
        currentUserLogin: String
    ) -> DiscoveredWorkNode? {
        guard let repo = node.repository,
            repo.isArchived != true,
            let nodeID = node.id,
            let number = node.number,
            let updatedAt = parseISO8601(node.updatedAt)
        else {
            return nil
        }
        let isPR = node.typeName == "PullRequest"
        let canonicalID = TaskCanonicalID(
            "\(isPR ? "pr" : "issue"):\(repo.owner.login.lowercased())/\(repo.name.lowercased())#\(number)")
        return DiscoveredWorkNode(
            canonicalID: canonicalID,
            nodeID: nodeID,
            repoOwner: repo.owner.login,
            repoName: repo.name,
            kind: isPR ? .pullRequest : .issue,
            number: number,
            isOpen: (node.state?.uppercased() ?? "OPEN") == "OPEN",
            isDraft: node.isDraft ?? false,
            updatedAt: updatedAt,
            sources: sources(for: slice, node: node, currentUserLogin: currentUserLogin)
        )
    }

    private static func sources(
        for slice: WorkSearchSlice,
        node: WorkNodeDTO,
        currentUserLogin: String
    ) -> Set<TaskSource> {
        switch slice {
        case .authoredPR: [.authoredPR]
        case .assignedPR: [.assignedPR]
        case .assignedIssue: [.assignedIssue]
        case .mention: [.directMention]
        case .ownedRepo: [.ownedRepository]
        case .reviewRequested:
            extractReviewRequestSources(from: node.reviewRequests, currentUserLogin: currentUserLogin)
        }
    }

    private struct ActivitySample {
        let date: Date
        let actorLogin: String?
        let isBot: Bool
    }

    private static func isBotActor(_ actor: ActorDTO?) -> Bool {
        (actor?.typeName == "Bot") || (actor?.login?.hasSuffix("[bot]") ?? false)
    }

    /// Resolves the most recent activity actor across issue/PR comments, PR reviews, and head commits so
    /// a reviewer's review or commit isn't overshadowed by an older comment from the PR author.
    private static func resolveLatestActivity(
        node: WorkNodeDTO,
        authorLogin: String,
        isAuthorBot: Bool,
        updatedAt: Date,
        currentUserLogin: String
    ) -> (lastHumanActivityAt: Date?, lastActivityByCurrentUser: Bool) {
        var samples: [ActivitySample] = []

        if let latestComment = node.comments?.nodes.compactMap({ $0 }).last,
            let date = parseISO8601(latestComment.updatedAt)
        {
            samples.append(
                ActivitySample(
                    date: date,
                    actorLogin: latestComment.author?.login,
                    isBot: isBotActor(latestComment.author)
                ))
        }
        if let latestReview = node.reviews?.nodes.compactMap({ $0 }).last,
            let date = parseISO8601(latestReview.submittedAt) ?? parseISO8601(latestReview.updatedAt)
        {
            samples.append(
                ActivitySample(
                    date: date,
                    actorLogin: latestReview.author?.login,
                    isBot: isBotActor(latestReview.author)
                ))
        }
        if let latestCommit = node.commits?.nodes.compactMap({ $0 }).last?.commit,
            let date = parseISO8601(latestCommit.committedDate)
        {
            let commitUser = latestCommit.author?.user
            samples.append(
                ActivitySample(
                    date: date,
                    actorLogin: commitUser?.login,
                    isBot: isBotActor(commitUser)
                ))
        }

        let newestHuman = samples.filter { !$0.isBot }.max { $0.date < $1.date }
        let lastHumanActivityAt: Date? =
            if let newestHuman {
                newestHuman.date
            } else if !isAuthorBot {
                updatedAt
            } else {
                nil
            }

        let newestSample = samples.max { $0.date < $1.date }
        let lastActorLogin = newestSample?.actorLogin ?? authorLogin
        let lastActivityByCurrentUser = lastActorLogin.caseInsensitiveCompare(currentUserLogin) == .orderedSame
        return (lastHumanActivityAt, lastActivityByCurrentUser)
    }

    private static func mapIssueMetadata(from node: WorkNodeDTO) -> IssueMetadata {
        let labels = node.labels?.nodes.compactMap { $0?.name } ?? []
        let issueType = node.issueType?.name
        var ancestors: [TaskCanonicalID] = []
        var seen: Set<TaskCanonicalID> = []
        var current = node.parent
        while let parent = current {
            let ownerLower = parent.repository.owner.login.lowercased()
            let repoLower = parent.repository.name.lowercased()
            let id = TaskCanonicalID("issue:\(ownerLower)/\(repoLower)#\(parent.number)")
            guard seen.insert(id).inserted else { break }
            ancestors.append(id)
            current = parent.parent
        }
        return IssueMetadata(
            labels: labels,
            issueType: issueType,
            ancestorIssueIDs: ancestors,
            openBlockerCount: node.issueDependenciesSummary?.blockedBy ?? 0
        )
    }

    private static func extractReviewRequestSources(
        from connection: ReviewRequestConnectionDTO?,
        currentUserLogin: String
    ) -> Set<TaskSource> {
        var result: Set<TaskSource> = []
        let nodes = connection?.nodes.compactMap { $0 } ?? []
        var foundDirect = false
        var teamSlugs: [String] = []

        for req in nodes {
            guard let reviewer = req.requestedReviewer else { continue }
            if reviewer.typeName == "User",
                let login = reviewer.login,
                login.caseInsensitiveCompare(currentUserLogin) == .orderedSame
            {
                foundDirect = true
            } else if reviewer.typeName == "Team", let slug = reviewer.slug, !slug.isEmpty {
                teamSlugs.append(slug)
            }
        }

        if foundDirect {
            result.insert(.reviewRequestedDirectly)
        } else if !teamSlugs.isEmpty {
            for slug in teamSlugs {
                result.insert(.reviewRequestedViaTeam(teamSlug: slug))
            }
        } else {
            // Fallback if search matched review-requested:@me but list was truncated or team hidden.
            result.insert(.reviewRequestedDirectly)
        }
        return result
    }

    private static func mapPRHealth(from node: WorkNodeDTO) -> PRHealth {
        let mergeableState: SignalAvailability<MergeableState>
        switch node.mergeable?.uppercased() {
        case "CONFLICTING":
            mergeableState = .known(.conflicting)
        case "UNKNOWN":
            mergeableState = .unknown(reason: "computing")
        case "MERGEABLE":
            switch node.mergeStateStatus?.uppercased() {
            case "DIRTY": mergeableState = .known(.conflicting)
            case "BEHIND": mergeableState = .known(.behind)
            case "BLOCKED": mergeableState = .known(.blocked)
            // Work searches omit `mergeStateStatus`; unresolved PRs must not look mergeable.
            case nil: mergeableState = .unknown(reason: "merge_state_unresolved")
            default: mergeableState = .known(.clean)
            }
        default:
            mergeableState = .unknown(reason: "unavailable")
        }

        let latestCommit = node.commits?.nodes.compactMap { $0 }.last?.commit
        let rollup = latestCommit?.statusCheckRollup
        let checksState: SignalAvailability<ChecksRollup>
        if let state = rollup?.state?.uppercased() {
            switch state {
            case "SUCCESS":
                checksState = .known(.passing)
            case "FAILURE", "ERROR":
                let failingCount = countFailingContexts(rollup?.contexts)
                checksState = .known(.failing(count: max(failingCount, 1)))
            case "PENDING", "EXPECTED":
                checksState = .known(.pending)
            default:
                checksState = .unknown(reason: state.lowercased())
            }
        } else {
            checksState = .unknown(reason: "no_checks")
        }

        let reviewDecision: SignalAvailability<ReviewDecision>
        switch node.reviewDecision?.uppercased() {
        case "APPROVED":
            reviewDecision = .known(.approved)
        case "CHANGES_REQUESTED":
            reviewDecision = .known(.changesRequested)
        case "REVIEW_REQUIRED":
            reviewDecision = .known(.reviewRequired)
        default:
            reviewDecision = .unknown(reason: "none")
        }

        let unresolvedThreads: SignalAvailability<Bool>
        if let threads = node.reviewThreads?.nodes.compactMap({ $0 }) {
            unresolvedThreads = .known(threads.contains { !$0.isResolved })
        } else {
            unresolvedThreads = .unknown(reason: "unavailable")
        }

        let workflowsAwaitingApprovalCount: Int =
            if canApproveWorkflows(viewerPermission: node.repository?.viewerPermission) {
                countWorkflowsAwaitingApproval(latestCommit?.checkSuites)
            } else {
                0
            }

        return PRHealth(
            isDraft: node.isDraft ?? false,
            mergeableState: mergeableState,
            checksState: checksState,
            reviewDecision: reviewDecision,
            hasUnresolvedReviewThreads: unresolvedThreads,
            additions: node.additions,
            deletions: node.deletions,
            workflowsAwaitingApprovalCount: workflowsAwaitingApprovalCount
        )
    }

    static func canApproveWorkflows(viewerPermission: String?) -> Bool {
        guard let permission = viewerPermission?.uppercased() else { return false }
        return permission == "ADMIN" || permission == "MAINTAIN" || permission == "WRITE"
    }

    static func countWorkflowsAwaitingApproval(_ checkSuites: CheckSuiteConnectionDTO?) -> Int {
        guard let nodes = checkSuites?.nodes else { return 0 }
        return nodes.compactMap { $0 }.filter { suite in
            suite.conclusion?.uppercased() == "ACTION_REQUIRED" && suite.workflowRun != nil
        }.count
    }

    static func pendingWorkflowRunIDs(from checkSuites: CheckSuiteConnectionDTO?) -> [Int] {
        guard let nodes = checkSuites?.nodes else { return [] }
        var seen: Set<Int> = []
        var ids: [Int] = []
        for suite in nodes.compactMap({ $0 }) {
            guard suite.conclusion?.uppercased() == "ACTION_REQUIRED",
                let runID = suite.workflowRun?.databaseId
            else {
                continue
            }
            if seen.insert(runID).inserted {
                ids.append(runID)
            }
        }
        return ids
    }

    private static func countFailingContexts(
        _ contexts: CommitChecksConnectionDTO.CommitWrapperDTO.CommitDTO.StatusCheckRollupDTO.ContextsDTO?
    ) -> Int {
        let failingCheckRunStates: Set<String> = [
            "FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE",
        ]
        let failingStatusStates: Set<String> = ["FAILURE", "ERROR"]
        let checkRuns = (contexts?.checkRunCountsByState ?? [])
            .filter { failingCheckRunStates.contains($0.state.uppercased()) }
        let statuses = (contexts?.statusContextCountsByState ?? [])
            .filter { failingStatusStates.contains($0.state.uppercased()) }
        return (checkRuns + statuses).reduce(0) { $0 + $1.count }
    }

    static func mapNotification(_ dto: NotificationDTO) -> TaskItem? {
        guard dto.repository.archived != true else { return nil }
        guard let updatedAt = parseISO8601(dto.updatedAt) else { return nil }
        let owner = dto.repository.owner.login
        let repo = dto.repository.name
        let ownerLower = owner.lowercased()
        let repoLower = repo.lowercased()

        let reason = NotificationReason(rawValue: dto.reason) ?? .other
        let parsedSubject = parseSubjectURL(dto.subject.url, subjectType: dto.subject.type, owner: owner, repo: repo)

        let canonicalID: TaskCanonicalID
        let kind: TaskKind
        let number: Int?
        let webURL: URL

        if let parsed = parsedSubject {
            kind = parsed.kind
            number = parsed.number
            canonicalID = TaskCanonicalID(
                "\(parsed.kind == .pullRequest ? "pr" : "issue"):\(ownerLower)/\(repoLower)#\(parsed.number)")
            webURL = parsed.webURL
        } else {
            kind = .notificationOnly
            number = nil
            canonicalID = TaskCanonicalID("notif:\(dto.id)")
            webURL =
                dto.repository.htmlURL.flatMap(URL.init(string:))
                ?? URL(string: "https://github.com/\(owner)/\(repo)")!
        }

        var sources: Set<TaskSource> = [.unreadNotification(reason: reason)]
        // Keep Stage 1 factual: GitHub uses `review_requested` for both direct and team reviews,
        // so only GraphQL's `reviewRequests` slice determines `.reviewRequestedDirectly` vs team.
        if reason == .mention {
            sources.insert(.directMention)
        }

        return TaskItem(
            canonicalID: canonicalID,
            repoOwner: owner,
            repoName: repo,
            kind: kind,
            number: number,
            title: dto.subject.title,
            url: webURL,
            authorLogin: "github",
            isAuthorBot: false,
            sources: sources,
            isOpen: true,
            updatedAt: updatedAt,
            lastHumanActivityAt: updatedAt,
            notificationThreadID: dto.id
        )
    }

    private static func parseSubjectURL(
        _ subjectURL: String?,
        subjectType: String,
        owner: String,
        repo: String
    ) -> (kind: TaskKind, number: Int, webURL: URL)? {
        guard let subjectURL, let url = URL(string: subjectURL) else { return nil }
        let parts = url.pathComponents
        guard let numStr = parts.last, let num = Int(numStr), parts.count >= 2 else { return nil }
        let segment = parts[parts.count - 2].lowercased()

        if segment == "pulls" || subjectType.lowercased() == "pullrequest" {
            guard let web = URL(string: "https://github.com/\(owner)/\(repo)/pull/\(num)") else { return nil }
            return (.pullRequest, num, web)
        }
        if segment == "issues" || subjectType.lowercased() == "issue" {
            guard let web = URL(string: "https://github.com/\(owner)/\(repo)/issues/\(num)") else { return nil }
            return (.issue, num, web)
        }
        return nil
    }

    static func mapCopilotTask(_ dto: CopilotTaskDTO, scope: WorkspaceScope, now: Date) -> TaskItem? {
        guard dto.repository?.archived != true, dto.archivedAt == nil else { return nil }
        guard let repoIdentity = extractCopilotRepoIdentity(from: dto) else { return nil }
        guard scope.matches(repoOwner: repoIdentity.owner) else { return nil }

        let updatedAt = parseISO8601(dto.updatedAt) ?? parseISO8601(dto.createdAt) ?? now
        let state = dto.state.flatMap(CopilotSessionState.init(rawValue:)) ?? .unknown
        let linkedPR = dto.artifacts?
            .first(where: { $0.type?.lowercased() == "pull" })
            .flatMap { $0.data?.number ?? $0.data?.id }

        let ownerLower = repoIdentity.owner.lowercased()
        let repoLower = repoIdentity.name.lowercased()

        let canonicalID: TaskCanonicalID
        let kind: TaskKind
        let number: Int?
        let itemURL: URL

        if let prNum = linkedPR {
            canonicalID = TaskCanonicalID("pr:\(ownerLower)/\(repoLower)#\(prNum)")
            kind = .pullRequest
            number = prNum
            itemURL =
                dto.htmlURL.flatMap(URL.init(string:))
                ?? URL(string: "https://github.com/\(repoIdentity.owner)/\(repoIdentity.name)/pull/\(prNum)")!
        } else {
            canonicalID = TaskCanonicalID("copilot:\(dto.id)")
            kind = .copilotSession
            number = nil
            itemURL =
                dto.htmlURL.flatMap(URL.init(string:))
                ?? URL(string: "https://github.com/\(repoIdentity.owner)/\(repoIdentity.name)/copilot/tasks/\(dto.id)")!
        }

        return TaskItem(
            canonicalID: canonicalID,
            repoOwner: repoIdentity.owner,
            repoName: repoIdentity.name,
            kind: kind,
            number: number,
            title: dto.name ?? dto.prompt ?? "Copilot cloud agent task",
            url: itemURL,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.copilotAgentTask(taskID: dto.id)],
            isOpen: state != .cancelled,
            updatedAt: updatedAt,
            lastHumanActivityAt: updatedAt,
            copilotState: state,
            linkedPRNumber: linkedPR
        )
    }

    private static func extractCopilotRepoIdentity(from dto: CopilotTaskDTO) -> (owner: String, name: String)? {
        if let fullName = dto.repository?.fullName {
            let parts = fullName.split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2 { return (parts[0], parts[1]) }
        }
        if let owner = dto.repository?.owner?.login, let name = dto.repository?.name {
            return (owner, name)
        }
        // Parse from html_url: https://github.com/{owner}/{repo}/copilot/tasks/{id}
        if let html = dto.htmlURL, let url = URL(string: html) {
            let comps = url.pathComponents.filter { $0 != "/" }
            if comps.count >= 2 {
                return (comps[0], comps[1])
            }
        }
        // Parse from API url: https://api.github.com/agents/repos/{owner}/{repo}/tasks/{id}
        if let apiURL = dto.url, let url = URL(string: apiURL) {
            let comps = url.pathComponents.filter { $0 != "/" }
            if let reposIdx = comps.firstIndex(of: "repos"), comps.count > reposIdx + 2 {
                return (comps[reposIdx + 1], comps[reposIdx + 2])
            }
        }
        return nil
    }
}
