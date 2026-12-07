public import Foundation
public import Domain
public import GitHubAPI
public import Storage
public import AI
public import AppCore

/// Everything that differs between a production launch and a `--uitesting` launch.
/// `AppContainerFactory` turns this into a fully wired `AppContainer`.
public struct AppDependencies: Sendable {
    public typealias NowFunction = @Sendable () -> Date
    public typealias SleepFunction = @Sendable (TimeInterval) async throws -> Void

    public static let defaultSleep: SleepFunction = { seconds in
        try await Task.sleep(for: .seconds(seconds))
    }

    public let configuration: AppConfiguration
    public let transport: any HTTPTransport
    public let cacheStore: any GitHubCacheStore
    public let validatorStore: any HTTPValidatorStore
    public let blobStore: any ArtifactBlobStore
    public let userStateStore: any UserStateStore
    public let activityLogStore: any ActivityLogStore
    public let tokenStore: any TokenStore
    public let preferencesStore: any PreferencesStore
    public let urlOpener: any URLOpening
    public let clipboardCopier: any ClipboardCopying
    public let aiPipeline: any AIPipelineExecuting
    public let now: NowFunction
    /// Delay used by the GitHub request executor between bounded read retries.
    public let requestRetrySleep: SleepFunction
    /// Delay used by coordinators for device-flow polling and background sync scheduling.
    public let coordinatorSleep: SleepFunction

    public init(
        configuration: AppConfiguration,
        transport: any HTTPTransport,
        cacheStore: any GitHubCacheStore,
        validatorStore: any HTTPValidatorStore,
        blobStore: any ArtifactBlobStore,
        userStateStore: any UserStateStore,
        activityLogStore: any ActivityLogStore,
        tokenStore: any TokenStore,
        preferencesStore: any PreferencesStore,
        urlOpener: any URLOpening,
        clipboardCopier: any ClipboardCopying,
        aiPipeline: any AIPipelineExecuting = DisabledAIPipeline(),
        now: @escaping NowFunction = Date.init,
        requestRetrySleep: @escaping SleepFunction = AppDependencies.defaultSleep,
        coordinatorSleep: @escaping SleepFunction = AppDependencies.defaultSleep
    ) {
        self.configuration = configuration
        self.transport = transport
        self.cacheStore = cacheStore
        self.validatorStore = validatorStore
        self.blobStore = blobStore
        self.userStateStore = userStateStore
        self.activityLogStore = activityLogStore
        self.tokenStore = tokenStore
        self.preferencesStore = preferencesStore
        self.urlOpener = urlOpener
        self.clipboardCopier = clipboardCopier
        self.aiPipeline = aiPipeline
        self.now = now
        self.requestRetrySleep = requestRetrySleep
        self.coordinatorSleep = coordinatorSleep
    }
}

extension AppDependencies {
    public static let preferencesSuiteName = "com.abraham.right-meow"
    public static let clientIDEnvironmentKey = "RIGHT_MEOW_GITHUB_CLIENT_ID"
    public static let clientIDInfoPlistKey = "RightMeowGitHubClientID"

    /// Production wiring: Keychain, on-disk SQLite stores, and real macOS I/O.
    public static func production(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleClientID: String? = Bundle.main.object(forInfoDictionaryKey: AppDependencies.clientIDInfoPlistKey) as? String
    ) -> AppDependencies {
        let clientID = resolveOAuthClientID(
            environmentValue: environment[clientIDEnvironmentKey],
            bundleValue: bundleClientID
        )
        let configuration = AppConfiguration(oauthClientID: clientID, isUITesting: false)

        let cacheStore: any GitHubCacheStore
        let validatorStore: any HTTPValidatorStore
        let blobStore: any ArtifactBlobStore
        let userStateStore: any UserStateStore
        let activityLogStore: any ActivityLogStore
        let tokenStore: any TokenStore

        if let paths = try? StoragePaths.macOSDefault(),
           let userDB = try? UserStateDatabase(databaseURL: paths.userStateDatabaseURL),
           let cacheDB = try? GitHubCacheDatabase(
               databaseURL: paths.githubCacheDatabaseURL,
               blobsDirectoryURL: paths.artifactBlobsDirectoryURL
           ),
           let diskBlobs = try? DiskArtifactBlobStore(
               blobsDirectoryURL: paths.artifactBlobsDirectoryURL,
               cacheDatabase: cacheDB
           ) {
            cacheStore = cacheDB
            validatorStore = cacheDB
            blobStore = diskBlobs
            userStateStore = userDB
            activityLogStore = userDB
            tokenStore = KeychainTokenStore()
        } else {
            cacheStore = InMemoryGitHubCacheStore()
            validatorStore = InMemoryHTTPValidatorStore()
            blobStore = InMemoryArtifactBlobStore()
            userStateStore = InMemoryUserStateStore()
            activityLogStore = InMemoryActivityLogStore()
            tokenStore = InMemoryTokenStore()
        }

        return AppDependencies(
            configuration: configuration,
            transport: URLSessionHTTPTransport(),
            cacheStore: cacheStore,
            validatorStore: validatorStore,
            blobStore: blobStore,
            userStateStore: userStateStore,
            activityLogStore: activityLogStore,
            tokenStore: tokenStore,
            preferencesStore: UserDefaultsPreferencesStore(suiteName: preferencesSuiteName),
            urlOpener: SystemURLOpener(),
            clipboardCopier: SystemClipboardCopier()
        )
    }

    /// Environment override wins over the Info.plist value, which wins over the built-in public client ID.
    public static func resolveOAuthClientID(environmentValue: String?, bundleValue: String?) -> String {
        for candidate in [environmentValue, bundleValue] {
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return AppConfiguration.defaultOAuthClientID
    }
}
