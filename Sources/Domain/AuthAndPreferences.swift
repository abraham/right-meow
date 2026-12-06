public import Foundation

public struct AuthenticatedUser: Codable, Equatable, Sendable {
    public let login: String
    public let displayName: String?
    public let avatarURL: URL?

    public init(login: String, displayName: String? = nil, avatarURL: URL? = nil) {
        self.login = login
        self.displayName = displayName
        self.avatarURL = avatarURL
    }
}

public struct AuthSession: Codable, Equatable, Sendable {
    public let accessToken: String
    public let user: AuthenticatedUser
    public let scopes: [String]
    public let createdAt: Date

    public init(accessToken: String, user: AuthenticatedUser, scopes: [String], createdAt: Date = Date()) {
        self.accessToken = accessToken
        self.user = user
        self.scopes = scopes
        self.createdAt = createdAt
    }
}

public struct DeviceCodeChallenge: Equatable, Sendable {
    public let deviceCode: String
    public let userCode: String
    public let verificationURI: URL
    public let expiresAt: Date
    public let pollIntervalSeconds: TimeInterval

    public init(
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

public enum DevicePollStatus: Equatable, Sendable {
    case waiting
    case expired
    case denied
    case failed(String)
}

public enum AuthFailureReason: Equatable, Sendable {
    case tokenExpiredOrRevoked
    case ssoRequired(organization: String?)
}

public enum AuthState: Equatable, Sendable {
    case unknown
    case signedOut
    case verifyingDevice(DeviceCodeChallenge, pollStatus: DevicePollStatus)
    case signedIn(AuthenticatedUser)
    case reauthenticationRequired(previousUser: AuthenticatedUser, reason: AuthFailureReason)
}

public struct AIPrivacyPreferences: Codable, Equatable, Sendable {
    public var onDeviceEnabled: Bool
    public var remoteCopilotSDKEnabled: Bool
    public var allowedOrganizations: [String]
    public var allowPrivateRepositories: Bool

    public static let disabled = Self(
        onDeviceEnabled: false,
        remoteCopilotSDKEnabled: false,
        allowedOrganizations: [],
        allowPrivateRepositories: false
    )

    public init(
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

public struct AppPreferences: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var rankingPolicy: RankingPolicy
    public var lastWorkspaceScope: WorkspaceScope?
    public var autoRefreshSeconds: TimeInterval
    public var sidebarVisible: Bool
    public var animationsEnabled: Bool
    public var aiPrivacy: AIPrivacyPreferences

    public static let `default` = Self()

    public init(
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

public enum ActivityCategory: String, Codable, Equatable, Sendable {
    case api
    case action
    case ai
    case auth
}

public enum ActivityOutcome: String, Codable, Equatable, Sendable {
    case ok
    case warning
    case error
}

public enum ActivityFilter: String, Equatable, CaseIterable, Sendable {
    case all
    case api
    case actions
    case errors
}

public struct ActivityEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let category: ActivityCategory
    public let summary: String
    public let endpointOrAction: String
    public let httpStatus: Int?
    public let durationMilliseconds: Int?
    public let outcome: ActivityOutcome
    public let redactedDetails: String?

    public init(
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

public struct RepositorySummary: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { fullName.lowercased() }
    public let owner: String
    public let name: String
    public let defaultBranch: String?
    public let isPrivate: Bool
    public let pushedAt: Date?

    public var fullName: String { "\(owner)/\(name)" }

    public init(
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

public struct RepoCapability: Equatable, Sendable {
    public let repoFullName: String
    public let copilotAvailable: Bool
    public let copilotBotGlobalID: String?
    public let defaultBranch: String?
    public let customAgents: [String]
    public let branches: [String]

    public init(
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
