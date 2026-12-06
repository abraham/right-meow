import Foundation

public enum WorkspaceScope: Codable, Equatable, Hashable, Sendable {
    /// Only repositories owned by the authenticated user.
    case personal(ownerLogin: String)
    /// Only repositories owned by the selected GitHub organization.
    case organization(login: String)

    public var ownerLogin: String {
        switch self {
        case .personal(let ownerLogin):
            ownerLogin
        case .organization(let login):
            login
        }
    }

    public var displayTitle: String {
        switch self {
        case .personal(let ownerLogin):
            "Personal (\(ownerLogin))"
        case .organization(let login):
            login
        }
    }

    public var scopeKey: String {
        switch self {
        case .personal(let ownerLogin):
            "personal:\(ownerLogin.lowercased())"
        case .organization(let login):
            "org:\(login.lowercased())"
        }
    }

    public func matches(repoOwner: String) -> Bool {
        repoOwner.caseInsensitiveCompare(ownerLogin) == .orderedSame
    }
}

public enum WorkspaceSSOStatus: String, Codable, Equatable, Sendable {
    case ok
    case ssoRequired
    case forbidden
}

public struct WorkspaceSummary: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { scope.scopeKey }
    public let scope: WorkspaceScope
    public let displayName: String?
    public let queuedCount: Int
    public let ssoStatus: WorkspaceSSOStatus

    public init(
        scope: WorkspaceScope,
        displayName: String? = nil,
        queuedCount: Int = 0,
        ssoStatus: WorkspaceSSOStatus = .ok
    ) {
        self.scope = scope
        self.displayName = displayName
        self.queuedCount = queuedCount
        self.ssoStatus = ssoStatus
    }
}
