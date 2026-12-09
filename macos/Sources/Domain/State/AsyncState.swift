package import Foundation

package struct PartialWarning: Equatable, Hashable, Sendable, Identifiable {
    package let id: String
    package let source: String
    package let message: String
    package let actionURL: URL?

    package init(id: String, source: String, message: String, actionURL: URL? = nil) {
        self.id = id
        self.source = source
        self.message = message
        self.actionURL = actionURL
    }
}

package struct LoadMetadata: Equatable, Sendable {
    package let isRefreshing: Bool
    package let partialWarnings: [PartialWarning]
    package let lastUpdated: Date?
    package let isFromCache: Bool

    package init(
        isRefreshing: Bool = false,
        partialWarnings: [PartialWarning] = [],
        lastUpdated: Date? = nil,
        isFromCache: Bool = false
    ) {
        self.isRefreshing = isRefreshing
        self.partialWarnings = partialWarnings
        self.lastUpdated = lastUpdated
        self.isFromCache = isFromCache
    }
}

package enum RetryKind: Equatable, Hashable, Sendable {
    case refresh
    case reauthenticate
    case openSSO(URL)
}

package struct RetryDescriptor: Equatable, Sendable {
    package let label: String
    package let kind: RetryKind

    package init(label: String, kind: RetryKind) {
        self.label = label
        self.kind = kind
    }
}

package enum AsyncState<Value: Equatable & Sendable, Failure: Equatable & Sendable>: Equatable, Sendable {
    case initial
    case loading(statusMessage: String?)
    case success(Value, metadata: LoadMetadata)
    case failure(Failure, previous: Value?, retry: RetryDescriptor)
}
