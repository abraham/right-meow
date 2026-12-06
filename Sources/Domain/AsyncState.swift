public import Foundation

public struct PartialWarning: Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let source: String
    public let message: String
    public let actionURL: URL?

    public init(id: String, source: String, message: String, actionURL: URL? = nil) {
        self.id = id
        self.source = source
        self.message = message
        self.actionURL = actionURL
    }
}

public struct LoadMetadata: Equatable, Sendable {
    public let isRefreshing: Bool
    public let partialWarnings: [PartialWarning]
    public let lastUpdated: Date?
    public let isFromCache: Bool

    public init(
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

public enum RetryKind: Equatable, Hashable, Sendable {
    case refresh
    case reauthenticate
    case openSSO(URL)
}

public struct RetryDescriptor: Equatable, Sendable {
    public let label: String
    public let kind: RetryKind

    public init(label: String, kind: RetryKind) {
        self.label = label
        self.kind = kind
    }
}

public enum AsyncState<Value: Equatable & Sendable, Failure: Equatable & Sendable>: Equatable, Sendable {
    case initial
    case loading(statusMessage: String?)
    case success(Value, metadata: LoadMetadata)
    case failure(Failure, previous: Value?, retry: RetryDescriptor)
}
