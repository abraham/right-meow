package import Domain
package import Foundation

// MARK: - Off-main Event Streams snapshot formatting

extension DisplaySnapshotBuilder {
    package func buildEventStreams(
        availability: EventStreamAvailability,
        pauseReason: EventStreamPauseReason?,
        limitReached: Bool,
        maxConcurrentStreams: Int,
        streams: [ActiveEventStream],
        now: Date = Date()
    ) -> EventStreamsSnapshot {
        assertNotMainThread()

        let overallStatus = EventStreamOverallStatus.resolve(
            availability: availability,
            pauseReason: pauseReason,
            limitReached: limitReached,
            streams: streams
        )

        // Ensure focused #1 PR always appears at the top of the popover list while preserving relative queue order.
        let ordered = streams.sorted { lhs, rhs in
            if lhs.isFocusedTask != rhs.isFocusedTask {
                return lhs.isFocusedTask
            }
            return false
        }
        let mappedStreams = ordered.map { buildStreamRow($0, now: now) }

        let slotSummary: String? =
            availability == .available && pauseReason == nil
            ? "\(streams.count) / \(maxConcurrentStreams) active"
            : nil

        switch overallStatus {
        case .live(let connectedCount):
            let plural = connectedCount == 1 ? "pull request" : "pull requests"
            return EventStreamsSnapshot(
                tone: .live,
                badgeText: "\(connectedCount)",
                statusTitle: "Live Event Streams",
                slotSummary: slotSummary,
                tooltip: "Streaming live events for \(connectedCount) \(plural)",
                accessibilityLabel: "Live event streams: \(connectedCount) active",
                streams: mappedStreams,
                emptyMessage: "No open pull requests in this workspace to stream.",
                limitReached: limitReached
            )

        case .connecting(let connectedCount, let totalCount):
            return EventStreamsSnapshot(
                tone: .warning,
                badgeText: totalCount > 0 ? "\(connectedCount)/\(totalCount)" : nil,
                statusTitle: "Connecting Streams...",
                slotSummary: slotSummary,
                tooltip: "Connecting to GitHub event streams (\(connectedCount) of \(totalCount) connected)",
                accessibilityLabel: "Connecting event streams: \(connectedCount) of \(totalCount)",
                streams: mappedStreams,
                emptyMessage: "Connecting to GitHub Event Streams...",
                limitReached: limitReached
            )

        case .degraded(let connectedCount, let totalCount):
            let tooltip: String =
                limitReached
                ? "GitHub event subscription limit reached; \(connectedCount) stream(s) active"
                : "Some event streams are reconnecting (\(connectedCount) of \(totalCount) connected)"
            return EventStreamsSnapshot(
                tone: .warning,
                badgeText: totalCount > 0 ? "\(connectedCount)/\(totalCount)" : nil,
                statusTitle: limitReached ? "Subscription Limit Reached" : "Reconnecting Streams",
                slotSummary: slotSummary,
                tooltip: tooltip,
                accessibilityLabel: "Event streams degraded: \(connectedCount) of \(totalCount)",
                streams: mappedStreams,
                emptyMessage: limitReached
                    ? "GitHub's 100 active subscription limit was reached. Remaining pull requests will sync via polling."
                    : "Reconnecting to GitHub Event Streams...",
                limitReached: limitReached
            )

        case .idle:
            return EventStreamsSnapshot(
                tone: .idle,
                badgeText: nil,
                statusTitle: "Event Streams Ready",
                slotSummary: slotSummary,
                tooltip: "Live event streaming ready — no open pull requests to watch",
                accessibilityLabel: "Event streams ready, 0 active",
                streams: mappedStreams,
                emptyMessage: "No open pull requests in this workspace to stream.",
                limitReached: false
            )

        case .paused(let reason):
            let (title, tooltip, emptyMessage, canQuickEnable): (String, String, String, Bool) =
                switch reason {
                case .disabledByUser:
                    (
                        "Event Streams Off",
                        "Live PR event streaming is turned off",
                        "Live pull request event streaming is turned off. Right Meow continues syncing via periodic polling.",
                        true
                    )
                case .offline:
                    (
                        "Paused (Offline)",
                        "Live event streaming paused while offline",
                        "Streaming is paused while offline. Streams will reconnect automatically when you're back online.",
                        false
                    )
                case .inactive:
                    (
                        "Paused (Background)",
                        "Live event streaming paused while inactive",
                        "Streaming pauses while the app is inactive and resumes automatically when you return.",
                        false
                    )
                case .unauthenticated:
                    (
                        "Paused (Signed Out)",
                        "Sign in to stream live pull request events",
                        "Sign in to GitHub to stream live pull request events.",
                        false
                    )
                }
            return EventStreamsSnapshot(
                tone: .paused,
                badgeText: nil,
                statusTitle: title,
                slotSummary: nil,
                tooltip: tooltip,
                accessibilityLabel: title,
                streams: [],
                emptyMessage: emptyMessage,
                limitReached: false,
                canQuickEnable: canQuickEnable
            )

        case .unavailable(let reason):
            let isPreview = reason == .previewNotEnabled
            let title = isPreview ? "Preview Unavailable" : "Host Unsupported"
            let tooltip =
                isPreview
                ? "GitHub Event Streams preview is not enabled for this account"
                : "GitHub Event Streams is only available on github.com"
            let emptyMessage =
                isPreview
                ? "GitHub Event Streams preview isn't enabled for this account yet. Right Meow continues syncing via polling."
                : "GitHub Event Streams is only available on github.com. Right Meow continues syncing via polling."
            return EventStreamsSnapshot(
                tone: .unavailable,
                badgeText: nil,
                statusTitle: title,
                slotSummary: nil,
                tooltip: tooltip,
                accessibilityLabel: title,
                streams: [],
                emptyMessage: emptyMessage,
                limitReached: false,
                canQuickEnable: false,
                docsURL: isPreview ? EventStreamsSnapshot.previewDocsURL : nil
            )
        }
    }

    private func buildStreamRow(_ stream: ActiveEventStream, now: Date) -> ActiveEventStreamSnapshot {
        let ref = "\(stream.repositoryFullName)#\(stream.prNumber)"
        let (tone, statusText): (ActiveEventStreamTone, String) =
            switch stream.connectionState {
            case .connected:
                if let lastEventAt = stream.lastEventAt {
                    (.connected, "Connected · event \(formatRelativePast(lastEventAt, relativeTo: now))")
                } else {
                    (.connected, "Connected · listening")
                }
            case .connecting:
                (.warning, "Connecting...")
            case .reconnecting(let attempt, let nextRetryAt):
                if let nextRetryAt, nextRetryAt > now {
                    (.warning, "Reconnecting in \(Int(ceil(nextRetryAt.timeIntervalSince(now))))s (attempt \(attempt))")
                } else {
                    (.warning, "Reconnecting (attempt \(attempt))...")
                }
            case .paused:
                (.paused, "Paused")
            case .failed(let message):
                (.error, message)
            }

        var tooltipParts: [String] = ["\(stream.eventTypes.count) PR event types"]
        if let expiresAt = stream.expiresAt {
            tooltipParts.append("expires in \(formatRemainingTime(until: expiresAt, relativeTo: now))")
        }
        if let lastEventType = stream.lastEventType {
            tooltipParts.append("last: \(Self.eventTypeLabel(lastEventType))")
        }

        return ActiveEventStreamSnapshot(
            id: stream.id,
            referenceLabel: ref,
            title: stream.title,
            url: stream.url,
            isFocusedTask: stream.isFocusedTask,
            tone: tone,
            statusText: statusText,
            detailTooltip: tooltipParts.joined(separator: " · ")
        )
    }

    private func formatRelativePast(_ date: Date, relativeTo now: Date) -> String {
        let seconds = Int(max(now.timeIntervalSince(date), 0))
        if seconds < 15 { return "just now" }
        if seconds < 60 { return "\(seconds)s ago" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        return "\(hours / 24)d ago"
    }

    private static func eventTypeLabel(_ type: GitHubEventType) -> String {
        switch type {
        case .pullRequestReviewSubmitted: "review submitted"
        case .pullRequestStateChanged: "state changed"
        case .pullRequestHeadChanged: "head updated"
        case .pullRequestMergeConflict: "merge conflict"
        case .pullRequestCheckSuiteStatusChanged: "check suite"
        case .unknown(let raw): raw
        }
    }
}
