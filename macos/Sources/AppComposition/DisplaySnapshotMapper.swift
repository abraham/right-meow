package import AppCore
import Domain
package import Foundation
import Storage
package import UI

/// Pure translation from AppCore's state into the pre-formatted snapshot the UI renders.
/// Runs off the main actor so `AppUIStore.commit(_:)` only has to assign values.
package struct DisplaySnapshotMapper: Sendable {
    private let builder: DisplaySnapshotBuilder

    package init(builder: DisplaySnapshotBuilder = DisplaySnapshotBuilder()) {
        self.builder = builder
    }

    package func displaySnapshot(from core: AppCoreSnapshot, now: Date) -> AppDisplaySnapshot {
        let detailInput = Self.focusedDetailInput(from: core.workspace.focusedDetail)
        let workspaceState: AsyncState<FocusQueueSnapshot, UIErrorDisplay> =
            switch core.workspace.loadState {
            case .initial:
                .initial
            case .loading(let message):
                .loading(statusMessage: message)
            case .success(let queue, let metadata):
                .success(focusQueue(from: queue, detail: detailInput, now: now), metadata: metadata)
            case .failure(let error, let previous, let retry):
                .failure(
                    UIErrorDisplay(title: error.title, message: error.message),
                    previous: previous.map { focusQueue(from: $0, detail: detailInput, now: now) },
                    retry: retry
                )
            }

        let activityLog = builder.buildActivityLog(
            isVisible: core.activity.isVisible,
            filter: core.activity.filter,
            entries: core.activity.entries,
            totalEntryCount: core.activity.totalEntryCount,
            warningOrErrorCount: core.activity.warningOrErrorCount,
            maxEntries: core.activity.maxEntries
        )

        let eventStreams = eventStreamsSnapshot(from: core.eventStreams, now: now)

        let snoozedInputs = core.snoozedTasks.map {
            SnoozedTaskInput(
                id: $0.canonicalID,
                title: $0.title,
                scopeTitle: $0.scope.displayTitle,
                snoozedUntil: $0.snoozedUntil
            )
        }

        return AppDisplaySnapshot(
            auth: core.auth,
            activeScope: core.workspace.activeScope,
            workspaces: core.workspace.workspaces,
            workspaceState: workspaceState,
            actionState: core.action,
            activityLog: activityLog,
            eventStreams: eventStreams,
            preferences: core.preferences,
            snoozedItems: builder.buildSnoozedItems(snoozedInputs, now: now)
        )
    }

    /// Formats only the Event Streams slice so stream state updates can avoid rebuilding the full workspace snapshot.
    package func eventStreamsSnapshot(from state: EventStreamsCoreState, now: Date) -> EventStreamsSnapshot {
        builder.buildEventStreams(
            availability: state.availability,
            pauseReason: state.pauseReason,
            limitReached: state.limitReached,
            maxConcurrentStreams: state.maxConcurrentStreams,
            streams: state.streams,
            now: now
        )
    }

    private func focusQueue(from queue: FocusQueueState, detail: FocusedTaskDetailInput?, now: Date)
        -> FocusQueueSnapshot
    {
        builder.buildFocusQueue(
            scope: queue.scope,
            rankedTasks: queue.rankedTasks,
            snoozedCount: queue.snoozedCount,
            skippedCount: queue.skippedCount,
            focusedDetail: detail,
            now: now
        )
    }

    private static func focusedDetailInput(from detail: FocusedTaskDetailCore?) -> FocusedTaskDetailInput? {
        guard let detail else { return nil }
        return FocusedTaskDetailInput(
            headRefName: detail.headRefName,
            baseRefName: detail.baseRefName,
            failingCheckNames: detail.failingCheckNames,
            mergeableState: detail.mergeableState,
            latestCommentAuthor: detail.latestCommentAuthor,
            latestCommentBody: detail.latestCommentBody,
            latestCommentUpdatedAt: detail.latestCommentUpdatedAt,
            bodyMarkdown: detail.bodyMarkdown,
            authorLogin: detail.authorLogin,
            authorAvatarData: detail.authorAvatarData,
            initiatorRole: detail.initiatorRole,
            initiatorLogin: detail.initiatorLogin,
            initiatorAvatarData: detail.initiatorAvatarData
        )
    }
}
