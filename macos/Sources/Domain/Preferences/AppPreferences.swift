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
    package var liveEventStreamingEnabled: Bool
    package var aiPrivacy: AIPrivacyPreferences

    package static let `default` = Self()

    package init(
        schemaVersion: Int = 1,
        rankingPolicy: RankingPolicy = .balanced,
        lastWorkspaceScope: WorkspaceScope? = nil,
        autoRefreshSeconds: TimeInterval = 60,
        sidebarVisible: Bool = false,
        animationsEnabled: Bool = true,
        liveEventStreamingEnabled: Bool = true,
        aiPrivacy: AIPrivacyPreferences = .disabled
    ) {
        self.schemaVersion = schemaVersion
        self.rankingPolicy = rankingPolicy
        self.lastWorkspaceScope = lastWorkspaceScope
        self.autoRefreshSeconds = min(max(autoRefreshSeconds, 30), 600)
        self.sidebarVisible = sidebarVisible
        self.animationsEnabled = animationsEnabled
        self.liveEventStreamingEnabled = liveEventStreamingEnabled
        self.aiPrivacy = aiPrivacy
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.default
        self.init(
            schemaVersion: try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? defaults.schemaVersion,
            rankingPolicy: try container.decodeIfPresent(RankingPolicy.self, forKey: .rankingPolicy)
                ?? defaults.rankingPolicy,
            lastWorkspaceScope: try container.decodeIfPresent(WorkspaceScope.self, forKey: .lastWorkspaceScope),
            autoRefreshSeconds: try container.decodeIfPresent(TimeInterval.self, forKey: .autoRefreshSeconds)
                ?? defaults.autoRefreshSeconds,
            sidebarVisible: try container.decodeIfPresent(Bool.self, forKey: .sidebarVisible)
                ?? defaults.sidebarVisible,
            animationsEnabled: try container.decodeIfPresent(Bool.self, forKey: .animationsEnabled)
                ?? defaults.animationsEnabled,
            liveEventStreamingEnabled: try container.decodeIfPresent(Bool.self, forKey: .liveEventStreamingEnabled)
                ?? defaults.liveEventStreamingEnabled,
            aiPrivacy: try container.decodeIfPresent(AIPrivacyPreferences.self, forKey: .aiPrivacy)
                ?? defaults.aiPrivacy
        )
    }
}
