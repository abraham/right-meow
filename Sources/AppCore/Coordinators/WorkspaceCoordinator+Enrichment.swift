import Foundation
import Domain
import GitHubAPI

// MARK: - Lazy focused-#1 enrichment

extension WorkspaceCoordinator {
    func currentFocusedDetail(
        for loadState: AsyncState<FocusQueueState, WorkspaceErrorDisplay>
    ) -> FocusedTaskDetailCore? {
        guard case .success(let queue, _) = loadState,
              let focused = queue.focusedTask,
              let detailTaskID = focusedDetailTaskID,
              detailTaskID == focused.item.canonicalID,
              let details = focusedPRDetails
        else {
            return nil
        }
        let latestComment = details.recentComments.last(where: { !$0.isAuthorBot }) ?? details.recentComments.last
        return FocusedTaskDetailCore(
            taskID: detailTaskID,
            headRefName: details.headRefName,
            baseRefName: details.baseRefName,
            failingCheckNames: details.failingChecks.map(\.name),
            latestCommentAuthor: latestComment?.authorLogin,
            latestCommentBody: latestComment?.body,
            latestCommentUpdatedAt: latestComment?.updatedAt,
            bodyMarkdown: details.body
        )
    }

    func scheduleFocusedEnrichmentIfNeeded(
        for loadState: AsyncState<FocusQueueState, WorkspaceErrorDisplay>,
        expectedEpoch: UInt64
    ) {
        enrichmentTask?.cancel()
        enrichmentTask = nil
        guard case .success(let queue, _) = loadState,
              let focused = queue.focusedTask,
              focused.item.kind == .pullRequest,
              let number = focused.item.number
        else {
            focusedPRDetails = nil
            focusedDetailTaskID = nil
            return
        }

        let taskID = focused.item.canonicalID
        if focusedDetailTaskID != taskID {
            focusedPRDetails = nil
            focusedDetailTaskID = nil
        }

        let owner = focused.item.repoOwner
        let repo = focused.item.repoName
        enrichmentTask = Task { [weak self] in
            guard let self else { return }
            do {
                let details = try await self.syncClient.fetchFocusedPRDetails(
                    owner: owner,
                    repo: repo,
                    number: number,
                    headSHA: nil
                )
                await self.storeFocusedDetails(details, for: taskID, expectedEpoch: expectedEpoch)
            } catch {
                // Lazy enrichment failures are non-fatal; base Focus Card remains intact.
            }
        }
    }

    private func storeFocusedDetails(
        _ details: FocusedPRDetails,
        for taskID: TaskCanonicalID,
        expectedEpoch: UInt64
    ) async {
        guard expectedEpoch == epoch else { return }
        guard case .success(let queue, _) = state.loadState,
              queue.focusedTask?.item.canonicalID == taskID
        else { return }
        focusedPRDetails = details
        focusedDetailTaskID = taskID
        state = WorkspaceCoreState(
            activeScope: state.activeScope,
            workspaces: state.workspaces,
            loadState: state.loadState,
            focusedDetail: currentFocusedDetail(for: state.loadState)
        )
        await observer(state)
    }
}
