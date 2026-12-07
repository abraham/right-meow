package import Foundation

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
