import Foundation

package enum WorkspaceScope: Codable, Equatable, Hashable, Sendable {
    /// Only repositories owned by the authenticated user.
    case personal(ownerLogin: String)
    /// Only repositories owned by the selected GitHub organization.
    case organization(login: String)

    package var ownerLogin: String {
        switch self {
        case .personal(let ownerLogin):
            ownerLogin
        case .organization(let login):
            login
        }
    }

    package var displayTitle: String {
        switch self {
        case .personal(let ownerLogin):
            "Personal (\(ownerLogin))"
        case .organization(let login):
            login
        }
    }

    package var scopeKey: String {
        switch self {
        case .personal(let ownerLogin):
            "personal:\(ownerLogin.lowercased())"
        case .organization(let login):
            "org:\(login.lowercased())"
        }
    }

    package func matches(repoOwner: String) -> Bool {
        repoOwner.caseInsensitiveCompare(ownerLogin) == .orderedSame
    }
}

package enum WorkspaceSSOStatus: String, Codable, Equatable, Sendable {
    case ok
    case ssoRequired
    case forbidden
}

package struct WorkspaceSummary: Identifiable, Equatable, Hashable, Sendable {
    package var id: String { scope.scopeKey }
    package let scope: WorkspaceScope
    package let displayName: String?
    package let queuedCount: Int
    package let ssoStatus: WorkspaceSSOStatus

    package init(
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
