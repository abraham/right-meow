import Domain
import Foundation
import GitHubAPI

// MARK: - Lazy focused-#1 enrichment

extension WorkspaceCoordinator {
    private static let maxCachedAvatars = 64

    func currentFocusedDetail(
        for loadState: AsyncState<FocusQueueState, WorkspaceErrorDisplay>
    ) -> FocusedTaskDetailCore? {
        guard case .success(let queue, _) = loadState,
            let focused = queue.focusedTask,
            let detailTaskID = focusedDetailTaskID,
            detailTaskID == focused.item.canonicalID,
            let detail = focusedTaskDetail
        else {
            return nil
        }
        return detail
    }

    func scheduleFocusedEnrichmentIfNeeded(
        for loadState: AsyncState<FocusQueueState, WorkspaceErrorDisplay>,
        expectedEpoch: UInt64
    ) {
        enrichmentTask?.cancel()
        enrichmentTask = nil
        guard case .success(let queue, _) = loadState,
            let focused = queue.focusedTask
        else {
            focusedPRDetails = nil
            focusedTaskDetail = nil
            focusedDetailTaskID = nil
            return
        }

        let item = focused.item
        let hasGitHubEntity = (item.kind == .pullRequest || item.kind == .issue) && item.number != nil
        guard hasGitHubEntity || item.authorAvatarURL != nil else {
            focusedPRDetails = nil
            focusedTaskDetail = nil
            focusedDetailTaskID = nil
            return
        }

        let taskID = item.canonicalID
        if focusedDetailTaskID != taskID {
            focusedPRDetails = nil
            focusedTaskDetail = nil
            focusedDetailTaskID = nil
        }

        let login = currentUserLogin ?? ""
        enrichmentTask = Task { [weak self] in
            guard let self else { return }
            await self.enrichFocusedTask(item, currentUserLogin: login, expectedEpoch: expectedEpoch)
        }
    }

    private func enrichFocusedTask(
        _ item: TaskItem,
        currentUserLogin: String,
        expectedEpoch: UInt64
    ) async {
        let taskID = item.canonicalID
        let owner = item.repoOwner
        let repo = item.repoName

        var prDetails: FocusedPRDetails?
        var actors: FocusedTaskActors?
        var comments: [TaskCommentSummary] = []

        if item.kind == .pullRequest, let number = item.number {
            async let detailsResult: FocusedPRDetails? = try? await syncClient.fetchFocusedPRDetails(
                owner: owner,
                repo: repo,
                number: number,
                headSHA: nil
            )
            async let actorsResult: FocusedTaskActors? = try? await syncClient.fetchFocusedTaskActors(
                task: item,
                currentUserLogin: currentUserLogin
            )
            prDetails = await detailsResult
            actors = await actorsResult
            comments = prDetails?.recentComments ?? []
        } else if item.kind == .issue, let number = item.number {
            async let actorsResult: FocusedTaskActors? = try? await syncClient.fetchFocusedTaskActors(
                task: item,
                currentUserLogin: currentUserLogin
            )
            async let commentsResult: [TaskCommentSummary] =
                item.sources.contains(.directMention)
                ? (try? await syncClient.fetchRecentComments(owner: owner, repo: repo, number: number)) ?? []
                : []
            actors = await actorsResult
            comments = await commentsResult
        }

        guard !Task.isCancelled else { return }

        let resolvedAuthorLogin = Self.effectiveAuthorLogin(
            detailLogin: actors?.author?.login, fallback: item.authorLogin)
        let authorAvatarURL = actors?.author?.avatarURL ?? item.authorAvatarURL

        var resolvedInitiator = actors?.initiator
        if resolvedInitiator == nil,
            item.sources.contains(.directMention),
            !currentUserLogin.isEmpty,
            let mentionComment = Self.latestMentionComment(in: comments, mentioning: currentUserLogin)
        {
            resolvedInitiator = TaskInitiator(
                role: .mentioned,
                actor: TaskActor(login: mentionComment.authorLogin, avatarURL: mentionComment.authorAvatarURL)
            )
        }

        // Suppress redundant initiators that match the author or represent a self-action by the current user.
        if let initiator = resolvedInitiator {
            let matchesAuthor =
                resolvedAuthorLogin.map { initiator.actor.login.caseInsensitiveCompare($0) == .orderedSame } ?? false
            let matchesCurrentUser =
                !currentUserLogin.isEmpty
                && initiator.actor.login.caseInsensitiveCompare(currentUserLogin) == .orderedSame
            if matchesAuthor || matchesCurrentUser {
                resolvedInitiator = nil
            }
        }

        async let authorAvatarData = loadAvatarData(for: authorAvatarURL)
        async let initiatorAvatarData = loadAvatarData(for: resolvedInitiator?.actor.avatarURL)
        let (authorBytes, initiatorBytes) = await (authorAvatarData, initiatorAvatarData)

        guard !Task.isCancelled else { return }

        let latestComment = comments.last(where: { !$0.isAuthorBot }) ?? comments.last
        let detail = FocusedTaskDetailCore(
            taskID: taskID,
            headRefName: prDetails?.headRefName,
            baseRefName: prDetails?.baseRefName,
            failingCheckNames: prDetails?.failingChecks.map(\.name) ?? [],
            mergeableState: prDetails?.mergeableState,
            latestCommentAuthor: latestComment?.authorLogin,
            latestCommentBody: latestComment?.body,
            latestCommentUpdatedAt: latestComment?.updatedAt,
            bodyMarkdown: prDetails?.body ?? actors?.body,
            authorLogin: actors?.author?.login,
            authorAvatarData: authorBytes,
            initiatorRole: resolvedInitiator?.role,
            initiatorLogin: resolvedInitiator?.actor.login,
            initiatorAvatarData: initiatorBytes
        )
        await storeFocusedDetails(prDetails: prDetails, detail: detail, for: taskID, expectedEpoch: expectedEpoch)
    }

    private func loadAvatarData(for url: URL?) async -> Data? {
        guard let url else { return nil }
        if let cached = avatarDataCache[url] {
            return cached
        }
        guard let data = try? await syncClient.fetchAvatarData(url: url), !data.isEmpty else {
            return nil
        }
        if avatarDataCache.count >= Self.maxCachedAvatars {
            avatarDataCache.removeAll(keepingCapacity: true)
        }
        avatarDataCache[url] = data
        return data
    }

    private func storeFocusedDetails(
        prDetails: FocusedPRDetails?,
        detail: FocusedTaskDetailCore,
        for taskID: TaskCanonicalID,
        expectedEpoch: UInt64
    ) async {
        guard expectedEpoch == epoch else { return }
        guard case .success(let queue, _) = state.loadState,
            queue.focusedTask?.item.canonicalID == taskID
        else { return }
        focusedPRDetails = prDetails
        focusedTaskDetail = detail
        focusedDetailTaskID = taskID
        state = WorkspaceCoreState(
            activeScope: state.activeScope,
            workspaces: state.workspaces,
            loadState: state.loadState,
            focusedDetail: currentFocusedDetail(for: state.loadState)
        )
        await observer(state)
    }

    private static func effectiveAuthorLogin(detailLogin: String?, fallback: String) -> String? {
        if let detailLogin, !detailLogin.isEmpty {
            return detailLogin
        }
        let lower = fallback.lowercased()
        if lower.isEmpty || lower == "github" || lower == "unknown" {
            return nil
        }
        return fallback
    }

    private static func latestMentionComment(
        in comments: [TaskCommentSummary],
        mentioning currentUserLogin: String
    ) -> TaskCommentSummary? {
        let escaped = NSRegularExpression.escapedPattern(for: currentUserLogin)
        guard
            let regex = try? NSRegularExpression(
                pattern: "(?<![A-Za-z0-9_-])@\(escaped)(?![A-Za-z0-9_-])",
                options: [.caseInsensitive]
            )
        else {
            return nil
        }
        return
            comments
            .sorted { $0.updatedAt < $1.updatedAt }
            .last { comment in
                guard comment.authorLogin.caseInsensitiveCompare(currentUserLogin) != .orderedSame else {
                    return false
                }
                let range = NSRange(comment.body.startIndex..., in: comment.body)
                return regex.firstMatch(in: comment.body, range: range) != nil
            }
    }
}
