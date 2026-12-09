package import AppCore
package import GitHubAPI

/// Single place that builds the GitHub clients and `AppContainer` from `AppDependencies`,
/// so production and `--uitesting` launches share identical wiring.
package enum AppContainerFactory {
    package static func makeContainer(
        dependencies: AppDependencies,
        traceHandler: @escaping @Sendable (APITraceEvent) async -> Void = { _ in }
    ) -> AppContainer {
        let configuration = dependencies.configuration
        let tokenStore = dependencies.tokenStore

        let executor = GitHubRequestExecutor(
            transport: dependencies.transport,
            streamingTransport: dependencies.streamingTransport,
            rateLimitTracker: RateLimitTracker(),
            tokenProvider: { try? await tokenStore.loadSession()?.accessToken },
            appVersion: configuration.appVersion,
            traceHandler: traceHandler,
            sleep: dependencies.requestRetrySleep,
            now: dependencies.now
        )
        let authClient = GitHubAuthClient(
            transport: dependencies.transport,
            clientID: configuration.oauthClientID,
            appVersion: configuration.appVersion,
            traceHandler: traceHandler
        )
        let syncClient = GitHubSyncClient(
            executor: executor,
            now: dependencies.now,
            grantedScopes: { (try? await tokenStore.loadSession())?.scopes ?? [] }
        )
        let actionClient = GitHubActionClient(executor: executor, now: dependencies.now)
        let eventStreamClient: (any GitHubEventStreamProviding)? =
            dependencies.streamingTransport != nil ? GitHubEventStreamClient(executor: executor) : nil

        return AppContainer(
            configuration: configuration,
            authClient: authClient,
            syncClient: syncClient,
            actionClient: actionClient,
            eventStreamClient: eventStreamClient,
            cacheStore: dependencies.cacheStore,
            validatorStore: dependencies.validatorStore,
            blobStore: dependencies.blobStore,
            userStateStore: dependencies.userStateStore,
            preferencesStore: dependencies.preferencesStore,
            activityLogStore: dependencies.activityLogStore,
            tokenStore: tokenStore,
            urlOpener: dependencies.urlOpener,
            clipboardCopier: dependencies.clipboardCopier,
            aiPipeline: dependencies.aiPipeline,
            sleep: dependencies.coordinatorSleep,
            now: dependencies.now
        )
    }
}
