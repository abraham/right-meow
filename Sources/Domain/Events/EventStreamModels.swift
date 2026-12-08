package import Foundation

/// Semantic GitHub Event Streams event types shared across Domain, AppCore, GitHubAPI, and UI.
/// GitHub's wire identifiers (e.g. `"com.github.pull_request.review.submitted.v1"`) live in GitHubAPI.
package enum GitHubEventType: Equatable, Hashable, Sendable {
    case pullRequestReviewSubmitted
    case pullRequestStateChanged
    case pullRequestHeadChanged
    case pullRequestMergeConflict
    case pullRequestCheckSuiteStatusChanged
    case unknown(String)

    /// All currently supported pull request event types subscribed together per PR.
    package static let allPullRequestEvents: [GitHubEventType] = [
        .pullRequestReviewSubmitted,
        .pullRequestStateChanged,
        .pullRequestHeadChanged,
        .pullRequestMergeConflict,
        .pullRequestCheckSuiteStatusChanged,
    ]
}

/// Account/host availability of the GitHub Event Streams preview API.
package enum EventStreamAvailability: Equatable, Hashable, Sendable {
    case unknown
    case available
    case previewNotEnabled
    case unsupportedHost
    case disabled
}

/// Why live event streaming is currently paused rather than actively maintaining SSE connections.
package enum EventStreamPauseReason: Equatable, Hashable, Sendable {
    case offline
    case inactive
    case unauthenticated
    case disabledByUser
}

/// Per-PR SSE connection lifecycle state.
package enum EventStreamConnectionState: Equatable, Hashable, Sendable {
    case connecting
    case connected
    case reconnecting(attempt: Int, nextRetryAt: Date?)
    case paused(EventStreamPauseReason)
    case failed(message: String)

    package var isConnected: Bool {
        if case .connected = self {
            return true
        }
        return false
    }

    package var isDegraded: Bool {
        switch self {
        case .reconnecting, .failed:
            return true
        case .connecting, .connected, .paused:
            return false
        }
    }
}

/// One pull request currently tracked by the live event streaming coordinator.
package struct ActiveEventStream: Identifiable, Equatable, Sendable {
    package let id: TaskCanonicalID
    package let repositoryFullName: String
    package let prNumber: Int
    package let title: String
    package let url: URL
    package let subscriptionID: String?
    package let eventTypes: [GitHubEventType]
    package let connectionState: EventStreamConnectionState
    package let connectedAt: Date?
    package let expiresAt: Date?
    package let lastEventAt: Date?
    package let lastEventType: GitHubEventType?
    package let isFocusedTask: Bool

    package init(
        id: TaskCanonicalID,
        repositoryFullName: String,
        prNumber: Int,
        title: String,
        url: URL,
        subscriptionID: String? = nil,
        eventTypes: [GitHubEventType] = GitHubEventType.allPullRequestEvents,
        connectionState: EventStreamConnectionState = .connecting,
        connectedAt: Date? = nil,
        expiresAt: Date? = nil,
        lastEventAt: Date? = nil,
        lastEventType: GitHubEventType? = nil,
        isFocusedTask: Bool = false
    ) {
        self.id = id
        self.repositoryFullName = repositoryFullName
        self.prNumber = prNumber
        self.title = title
        self.url = url
        self.subscriptionID = subscriptionID
        self.eventTypes = eventTypes
        self.connectionState = connectionState
        self.connectedAt = connectedAt
        self.expiresAt = expiresAt
        self.lastEventAt = lastEventAt
        self.lastEventType = lastEventType
        self.isFocusedTask = isFocusedTask
    }
}

/// Aggregate streaming health shown by the always-present header indicator and popover.
package enum EventStreamOverallStatus: Equatable, Hashable, Sendable {
    case live(connectedCount: Int)
    case connecting(connectedCount: Int, totalCount: Int)
    case degraded(connectedCount: Int, totalCount: Int)
    case idle
    case paused(EventStreamPauseReason)
    case unavailable(EventStreamAvailability)

    package static func resolve(
        availability: EventStreamAvailability,
        pauseReason: EventStreamPauseReason?,
        limitReached: Bool,
        streams: [ActiveEventStream]
    ) -> EventStreamOverallStatus {
        if availability == .disabled || pauseReason == .disabledByUser {
            return .paused(.disabledByUser)
        }
        switch availability {
        case .previewNotEnabled, .unsupportedHost:
            return .unavailable(availability)
        case .unknown:
            if let pauseReason {
                return .paused(pauseReason)
            }
            return .idle
        case .disabled:
            return .paused(.disabledByUser)
        case .available:
            if let pauseReason {
                return .paused(pauseReason)
            }
            guard !streams.isEmpty else {
                return limitReached ? .degraded(connectedCount: 0, totalCount: 0) : .idle
            }
            let connectedCount = streams.count { $0.connectionState.isConnected }
            let hasDegraded = limitReached || streams.contains { $0.connectionState.isDegraded }
            if hasDegraded {
                return .degraded(connectedCount: connectedCount, totalCount: streams.count)
            }
            if connectedCount < streams.count {
                return .connecting(connectedCount: connectedCount, totalCount: streams.count)
            }
            return .live(connectedCount: connectedCount)
        }
    }
}
