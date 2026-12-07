package import Foundation

package struct AuthenticatedUser: Codable, Equatable, Sendable {
    package let login: String
    package let displayName: String?
    package let avatarURL: URL?

    package init(login: String, displayName: String? = nil, avatarURL: URL? = nil) {
        self.login = login
        self.displayName = displayName
        self.avatarURL = avatarURL
    }
}

package struct AuthSession: Codable, Equatable, Sendable {
    package let accessToken: String
    package let user: AuthenticatedUser
    package let scopes: [String]
    package let createdAt: Date

    package init(accessToken: String, user: AuthenticatedUser, scopes: [String], createdAt: Date = Date()) {
        self.accessToken = accessToken
        self.user = user
        self.scopes = scopes
        self.createdAt = createdAt
    }
}

package struct DeviceCodeChallenge: Equatable, Sendable {
    package let deviceCode: String
    package let userCode: String
    package let verificationURI: URL
    package let expiresAt: Date
    package let pollIntervalSeconds: TimeInterval

    package init(
        deviceCode: String,
        userCode: String,
        verificationURI: URL,
        expiresAt: Date,
        pollIntervalSeconds: TimeInterval
    ) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURI = verificationURI
        self.expiresAt = expiresAt
        self.pollIntervalSeconds = pollIntervalSeconds
    }
}

package enum DevicePollStatus: Equatable, Sendable {
    case waiting
    case expired
    case denied
    case failed(String)
}

package enum AuthFailureReason: Equatable, Sendable {
    case tokenExpiredOrRevoked
    case ssoRequired(organization: String?)
}

package enum AuthState: Equatable, Sendable {
    case unknown
    case signedOut
    case verifyingDevice(DeviceCodeChallenge, pollStatus: DevicePollStatus)
    case signedIn(AuthenticatedUser)
    case reauthenticationRequired(previousUser: AuthenticatedUser, reason: AuthFailureReason)
}

package struct AIPrivacyPreferences: Codable, Equatable, Sendable {
    package var onDeviceEnabled: Bool
    package var remoteCopilotSDKEnabled: Bool
    package var allowedOrganizations: [String]
    package var allowPrivateRepositories: Bool

    package static let disabled = Self(
        onDeviceEnabled: false,
        remoteCopilotSDKEnabled: false,
        allowedOrganizations: [],
        allowPrivateRepositories: false
    )

    package init(
        onDeviceEnabled: Bool = false,
        remoteCopilotSDKEnabled: Bool = false,
        allowedOrganizations: [String] = [],
        allowPrivateRepositories: Bool = false
    ) {
        self.onDeviceEnabled = onDeviceEnabled
        self.remoteCopilotSDKEnabled = remoteCopilotSDKEnabled
        self.allowedOrganizations = allowedOrganizations
        self.allowPrivateRepositories = allowPrivateRepositories
    }
}

package struct AppPreferences: Codable, Equatable, Sendable {
    package var schemaVersion: Int
    package var rankingPolicy: RankingPolicy
    package var lastWorkspaceScope: WorkspaceScope?
    package var autoRefreshSeconds: TimeInterval
    package var sidebarVisible: Bool
    package var animationsEnabled: Bool
    package var aiPrivacy: AIPrivacyPreferences

    package static let `default` = Self()

    package init(
        schemaVersion: Int = 1,
        rankingPolicy: RankingPolicy = .balanced,
        lastWorkspaceScope: WorkspaceScope? = nil,
        autoRefreshSeconds: TimeInterval = 60,
        sidebarVisible: Bool = false,
        animationsEnabled: Bool = true,
        aiPrivacy: AIPrivacyPreferences = .disabled
    ) {
        self.schemaVersion = schemaVersion
        self.rankingPolicy = rankingPolicy
        self.lastWorkspaceScope = lastWorkspaceScope
        self.autoRefreshSeconds = min(max(autoRefreshSeconds, 30), 600)
        self.sidebarVisible = sidebarVisible
        self.animationsEnabled = animationsEnabled
        self.aiPrivacy = aiPrivacy
    }
}

package enum ActivityCategory: String, Codable, Equatable, Sendable {
    case api
    case action
    case ai
    case auth
}

package enum ActivityOutcome: String, Codable, Equatable, Sendable {
    case ok
    case warning
    case error
}

package enum ActivityFilter: String, Equatable, CaseIterable, Sendable {
    case all
    case api
    case actions
    case errors
}

package struct ActivityEntry: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let timestamp: Date
    package let category: ActivityCategory
    package let summary: String
    package let endpointOrAction: String
    package let httpStatus: Int?
    package let durationMilliseconds: Int?
    package let outcome: ActivityOutcome
    package let redactedDetails: String?

    package init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        category: ActivityCategory,
        summary: String,
        endpointOrAction: String,
        httpStatus: Int? = nil,
        durationMilliseconds: Int? = nil,
        outcome: ActivityOutcome,
        redactedDetails: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.summary = summary
        self.endpointOrAction = endpointOrAction
        self.httpStatus = httpStatus
        self.durationMilliseconds = durationMilliseconds
        self.outcome = outcome
        self.redactedDetails = redactedDetails
    }
}

package struct RepositorySummary: Identifiable, Equatable, Hashable, Sendable {
    package var id: String { fullName.lowercased() }
    package let owner: String
    package let name: String
    package let defaultBranch: String?
    package let isPrivate: Bool
    package let pushedAt: Date?

    package var fullName: String { "\(owner)/\(name)" }

    package init(
        owner: String,
        name: String,
        defaultBranch: String? = nil,
        isPrivate: Bool = false,
        pushedAt: Date? = nil
    ) {
        self.owner = owner
        self.name = name
        self.defaultBranch = defaultBranch
        self.isPrivate = isPrivate
        self.pushedAt = pushedAt
    }
}

package struct RepoCapability: Equatable, Sendable {
    package let repoFullName: String
    package let copilotAvailable: Bool
    package let copilotBotGlobalID: String?
    package let defaultBranch: String?
    package let customAgents: [String]
    package let branches: [String]

    package init(
        repoFullName: String,
        copilotAvailable: Bool,
        copilotBotGlobalID: String? = nil,
        defaultBranch: String? = nil,
        customAgents: [String] = [],
        branches: [String] = []
    ) {
        self.repoFullName = repoFullName
        self.copilotAvailable = copilotAvailable
        self.copilotBotGlobalID = copilotBotGlobalID
        self.defaultBranch = defaultBranch
        self.customAgents = customAgents
        self.branches = branches
    }
}
