import AI
package import AppCore
package import Domain
package import Foundation
package import GitHubAPI
package import Storage

/// Everything that differs between a production launch and a `--uitesting` launch.
/// `AppContainerFactory` turns this into a fully wired `AppContainer`.
package struct AppDependencies: Sendable {
    package typealias NowFunction = @Sendable () -> Date
    package typealias SleepFunction = @Sendable (TimeInterval) async throws -> Void

    package static let defaultSleep: SleepFunction = { seconds in
        try await Task.sleep(for: .seconds(seconds))
    }

    package let configuration: AppConfiguration
    package let transport: any HTTPTransport
    package let streamingTransport: (any HTTPStreamingTransport)?
    package let cacheStore: any GitHubCacheStore
    package let validatorStore: any HTTPValidatorStore
    package let blobStore: any ArtifactBlobStore
    package let userStateStore: any UserStateStore
    package let activityLogStore: any ActivityLogStore
    package let tokenStore: any TokenStore
    package let preferencesStore: any PreferencesStore
    package let urlOpener: any URLOpening
    package let clipboardCopier: any ClipboardCopying
    package let aiPipeline: any AIPipelineExecuting
    package let now: NowFunction
    /// Delay used by the GitHub request executor between bounded read retries.
    package let requestRetrySleep: SleepFunction
    /// Delay used by coordinators for device-flow polling and background sync scheduling.
    package let coordinatorSleep: SleepFunction

    package init(
        configuration: AppConfiguration,
        transport: any HTTPTransport,
        streamingTransport: (any HTTPStreamingTransport)? = nil,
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
        self.streamingTransport = streamingTransport ?? (transport as? any HTTPStreamingTransport)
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
    package static let preferencesSuiteName = "com.abraham.right-meow"
    package static let clientIDEnvironmentKey = "RIGHT_MEOW_GITHUB_CLIENT_ID"
    package static let clientIDInfoPlistKey = "RightMeowGitHubClientID"
    package static let versionInfoPlistKey = "CFBundleShortVersionString"

    /// Production wiring: Keychain, on-disk SQLite stores, and real macOS I/O.
    /// Throws instead of falling back to in-memory storage, which would silently lose sign-in and history.
    package static func production(
        paths: StoragePaths? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleClientID: String? = Bundle.main.object(forInfoDictionaryKey: AppDependencies.clientIDInfoPlistKey)
            as? String,
        bundleVersion: String? = Bundle.main.object(forInfoDictionaryKey: AppDependencies.versionInfoPlistKey)
            as? String
    ) throws(StorageStartupError) -> AppDependencies {
        let clientID = resolveOAuthClientID(
            environmentValue: environment[clientIDEnvironmentKey],
            bundleValue: bundleClientID
        )
        let appVersion = resolveAppVersion(bundleValue: bundleVersion)
        let configuration = AppConfiguration(oauthClientID: clientID, appVersion: appVersion, isUITesting: false)

        let storagePaths: StoragePaths
        if let paths {
            storagePaths = paths
        } else {
            do {
                storagePaths = try StoragePaths.macOSDefault()
            } catch {
                throw StorageStartupError(component: .storageLocation, location: nil, underlying: error)
            }
        }

        let userDB: UserStateDatabase
        do {
            userDB = try UserStateDatabase(databaseURL: storagePaths.userStateDatabaseURL)
        } catch {
            throw StorageStartupError(
                component: .userState, location: storagePaths.userStateDatabaseURL, underlying: error)
        }

        let cacheDB: GitHubCacheDatabase
        do {
            cacheDB = try GitHubCacheDatabase(
                databaseURL: storagePaths.githubCacheDatabaseURL,
                blobsDirectoryURL: storagePaths.artifactBlobsDirectoryURL
            )
        } catch {
            throw StorageStartupError(
                component: .githubCache, location: storagePaths.githubCacheDatabaseURL, underlying: error)
        }

        let blobStore: DiskArtifactBlobStore
        do {
            blobStore = try DiskArtifactBlobStore(
                blobsDirectoryURL: storagePaths.artifactBlobsDirectoryURL,
                cacheDatabase: cacheDB
            )
        } catch {
            throw StorageStartupError(
                component: .artifactBlobs, location: storagePaths.artifactBlobsDirectoryURL, underlying: error)
        }

        return AppDependencies(
            configuration: configuration,
            transport: URLSessionHTTPTransport(),
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            blobStore: blobStore,
            userStateStore: userDB,
            activityLogStore: userDB,
            tokenStore: KeychainTokenStore(),
            preferencesStore: UserDefaultsPreferencesStore(suiteName: preferencesSuiteName),
            urlOpener: SystemURLOpener(),
            clipboardCopier: SystemClipboardCopier()
        )
    }

    /// Environment override wins over the Info.plist value, which wins over the built-in public client ID.
    package static func resolveOAuthClientID(environmentValue: String?, bundleValue: String?) -> String {
        for candidate in [environmentValue, bundleValue] {
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return AppConfiguration.defaultOAuthClientID
    }

    /// Uses the packaged bundle's `CFBundleShortVersionString`, falling back to `AppVersion.fallback` for unbundled runs.
    package static func resolveAppVersion(bundleValue: String?) -> String {
        let trimmed = bundleValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? AppVersion.fallback : trimmed
    }
}
