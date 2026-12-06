import SwiftUI
import Domain
import GitHubAPI
import Storage
import AI
import AppCore
import UI

@main
enum RightMeowMain {
    @MainActor
    static func main() {
        let options = UITestingLaunchOptions.parse(arguments: CommandLine.arguments)
        if options.isUITesting && options.smokeVerify {
            UITestingSmokeDriver.runAndExit(options: options)
        } else {
            RightMeowApp.main()
        }
    }
}

@MainActor
struct RightMeowApp: App {
    private let store: AppUIStore
    private let coordinatorBox: AppCoreBridge

    init() {
        let options = UITestingLaunchOptions.parse(arguments: CommandLine.arguments)
        let bridge = AppCoreBridge(launchOptions: options)
        let uiStore = AppUIStore { intent in
            Task.detached(priority: .userInitiated) {
                await bridge.forward(intent)
            }
        }
        self.coordinatorBox = bridge
        self.store = uiStore

        Task.detached(priority: .userInitiated) {
            await bridge.start(attaching: uiStore)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView(store: store)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 900, height: 660)
        .commands {
            CommandMenu("Focus") {
                Button("Switch Workspace") {
                    store.toggleWorkspaceSwitcher()
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("Refresh Workspace") {
                    store.send(.refreshWorkspace)
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("Toggle Activity Log") {
                    store.send(.toggleSidebar)
                }
                .keyboardShortcut("l", modifiers: .command)
            }
        }

        Settings {
            SettingsView(store: store)
        }
    }
}

/// Actor bridging off-main AppCore snapshots through DisplaySnapshotBuilder into @MainActor AppUIStore.
actor AppCoreBridge {
    private let snapshotBuilder = DisplaySnapshotBuilder()
    private let launchOptions: UITestingLaunchOptions
    private var container: AppContainer?
    private var uiStore: AppUIStore?
    private var fixedDate: Date?

    init(launchOptions: UITestingLaunchOptions) {
        self.launchOptions = launchOptions
    }

    func start(attaching uiStore: AppUIStore) async {
        assertNotMainThread()
        self.uiStore = uiStore

        if launchOptions.isUITesting {
            let scenario = launchOptions.scenario ?? .authenticatedFocus
            let seeded = await UITestingFixtureSeeder.makeContext(for: scenario)
            self.fixedDate = seeded.fixedDate

            let config = AppConfiguration(
                oauthClientID: "uitesting-client",
                isUITesting: true,
                enableBackgroundPolling: false
            )
            let rateLimitTracker = RateLimitTracker()
            let executor = GitHubRequestExecutor(
                transport: seeded.transport,
                rateLimitTracker: rateLimitTracker,
                tokenProvider: { try? await seeded.tokenStore.loadSession()?.accessToken },
                traceHandler: { [weak self] trace in
                    await self?.forwardAPITrace(trace)
                },
                sleep: { _ in },
                now: { seeded.fixedDate }
            )
            let authClient = GitHubAuthClient(
                transport: seeded.transport,
                clientID: config.oauthClientID,
                traceHandler: { [weak self] trace in
                    await self?.forwardAPITrace(trace)
                }
            )
            let syncClient = GitHubSyncClient(executor: executor, now: { seeded.fixedDate })
            let actionClient = GitHubActionClient(executor: executor, now: { seeded.fixedDate })

            let builtContainer = AppContainer(
                configuration: config,
                authClient: authClient,
                syncClient: syncClient,
                actionClient: actionClient,
                cacheStore: seeded.cacheStore,
                validatorStore: seeded.validatorStore,
                blobStore: seeded.blobStore,
                userStateStore: seeded.userStateStore,
                preferencesStore: seeded.preferencesStore,
                activityLogStore: seeded.activityLogStore,
                tokenStore: seeded.tokenStore,
                urlOpener: seeded.urlOpener,
                clipboardCopier: seeded.clipboardCopier,
                aiPipeline: DisabledAIPipeline(),
                sleep: { _ in try await Task.sleep(for: .seconds(60)) },
                now: { seeded.fixedDate }
            )
            self.container = builtContainer

            await builtContainer.setStateObserver { [weak self] snapshot in
                await self?.publish(snapshot)
            }
            await builtContainer.start()
            return
        }

        let envClientID = ProcessInfo.processInfo.environment["RIGHT_MEOW_GITHUB_CLIENT_ID"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let plistClientID = (Bundle.main.object(forInfoDictionaryKey: "RightMeowGitHubClientID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let clientID = !envClientID.isEmpty
            ? envClientID
            : (!plistClientID.isEmpty ? plistClientID : AppConfiguration.defaultOAuthClientID)
        let config = AppConfiguration(oauthClientID: clientID, isUITesting: false)
        let transport = URLSessionHTTPTransport()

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

        let githubClient = GitHubClient(
            transport: transport,
            clientID: config.oauthClientID,
            tokenProvider: { try? await tokenStore.loadSession()?.accessToken },
            traceHandler: { [weak self] trace in
                await self?.forwardAPITrace(trace)
            }
        )
        let preferencesStore = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow")

        let builtContainer = AppContainer(
            configuration: config,
            authClient: githubClient,
            syncClient: githubClient,
            actionClient: githubClient,
            cacheStore: cacheStore,
            validatorStore: validatorStore,
            blobStore: blobStore,
            userStateStore: userStateStore,
            preferencesStore: preferencesStore,
            activityLogStore: activityLogStore,
            tokenStore: tokenStore,
            urlOpener: SystemURLOpener(),
            clipboardCopier: SystemClipboardCopier(),
            aiPipeline: DisabledAIPipeline()
        )
        self.container = builtContainer

        await builtContainer.setStateObserver { [weak self] snapshot in
            await self?.publish(snapshot)
        }
        await builtContainer.start()
    }

    func shutdown() async {
        await container?.shutdown()
    }

    private func forwardAPITrace(_ trace: APITraceEvent) async {
        await container?.recordAPITrace(trace)
    }

    func forward(_ intent: UIIntent) async {
        guard let container else { return }
        if case .prepareCopilotDelegation(let owner, let repo) = intent {
            let targetStore = uiStore
            if let capability = try? await container.prepareCopilotDelegation(owner: owner, repo: repo),
               let targetStore {
                await MainActor.run {
                    targetStore.applyCopilotCapability(capability)
                }
            }
            return
        }
        let coreIntent: AppIntent = switch intent {
        case .startDeviceSignIn: .startDeviceSignIn
        case .cancelSignIn: .cancelSignIn
        case .copyDeviceCode: .copyDeviceCode
        case .openDeviceVerificationPage: .openDeviceVerificationPage
        case .signOut: .signOut
        case .selectWorkspace(let scope): .selectWorkspace(scope)
        case .refreshWorkspace: .refreshWorkspace
        case .updateRankingPolicy(let policy): .updateRankingPolicy(policy)
        case .updatePreferences(let prefs): .updatePreferences(prefs)
        case .clearLocalCache: .clearLocalCache
        case .unsnoozeAll: .unsnoozeAll
        case .toggleSidebar: .toggleSidebar
        case .selectActivityFilter(let filter): .selectActivityFilter(filter)
        case .copyActivityLog: .copyActivityLog
        case .clearActivityLog: .clearActivityLog
        case .skipFocusedTask: .skipFocusedTask
        case .openExternalURL(let url): .openExternalURL(url)
        case .submitComment(let taskID, let body):
            .submitComment(taskID: taskID, body: body)
        case .submitPRReview(let taskID, let mode, let body):
            .submitPRReview(
                taskID: taskID,
                event: Self.mapReviewEvent(mode),
                body: body
            )
        case .confirmCloseOrReopen(let taskID, let isClosing, let reason):
            .closeOrReopenTask(
                taskID: taskID,
                isClosing: isClosing,
                issueReason: reason.map { $0 == .completed ? .completed : .notPlanned }
            )
        case .undoCloseReopen(let taskID):
            .undoCloseReopen(taskID: taskID)
        case .markNotificationRead(let taskID):
            .markNotificationRead(taskID: taskID)
        case .prepareCopilotDelegation:
            .refreshWorkspace
        case .submitCopilotDelegation(let submission):
            switch submission.mode {
            case .assignIssue:
                if let taskID = submission.taskID {
                    .assignIssueToCopilot(
                        taskID: taskID,
                        assignment: CopilotIssueAssignment(
                            targetRepo: submission.targetRepository,
                            baseBranch: submission.baseBranch,
                            customInstructions: submission.instructionsOrPrompt,
                            customAgent: submission.customAgent,
                            model: submission.model
                        )
                    )
                } else {
                    .refreshWorkspace
                }
            case .standaloneTask:
                {
                    let parts = submission.targetRepository.split(separator: "/", maxSplits: 1).map(String.init)
                    if parts.count == 2 {
                        return .startStandaloneCopilotTask(
                            owner: parts[0],
                            repo: parts[1],
                            request: StartCopilotTaskRequest(
                                prompt: submission.instructionsOrPrompt,
                                baseRef: submission.baseBranch,
                                model: submission.model,
                                customAgent: submission.customAgent,
                                createPullRequest: true
                            )
                        )
                    }
                    return .refreshWorkspace
                }()
            }
        case .snoozeFocusedTask(let taskID, let until):
            .snoozeTask(taskID: taskID, until: until)
        case .unsnoozeTask(let taskID):
            .unsnoozeTask(taskID)
        }
        await container.handle(coreIntent)
    }

    private static func mapReviewEvent(_ mode: InlineComposerMode) -> ReviewEvent {
        switch mode {
        case .approve: .approve
        case .requestChanges: .requestChanges
        case .commentOnly: .comment
        }
    }

    private func publish(_ core: AppCoreSnapshot) async {
        assertNotMainThread()
        let workspaceState: AsyncState<FocusQueueSnapshot, UIErrorDisplay> = switch core.workspace.loadState {
        case .initial:
            .initial
        case .loading(let msg):
            .loading(statusMessage: msg)
        case .success(let queue, let meta):
            .success(
                snapshotBuilder.buildFocusQueue(
                    scope: queue.scope,
                    rankedTasks: queue.rankedTasks,
                    snoozedCount: queue.snoozedCount
                ),
                metadata: meta
            )
        case .failure(let err, let prev, let retry):
            .failure(
                UIErrorDisplay(title: err.title, message: err.message),
                previous: prev.map {
                    snapshotBuilder.buildFocusQueue(
                        scope: $0.scope,
                        rankedTasks: $0.rankedTasks,
                        snoozedCount: $0.snoozedCount
                    )
                },
                retry: retry
            )
        }

        let activityLog = snapshotBuilder.buildActivityLog(
            isVisible: core.activity.isVisible,
            filter: core.activity.filter,
            entries: core.activity.entries,
            totalEntryCount: core.activity.totalEntryCount,
            warningOrErrorCount: core.activity.warningOrErrorCount,
            maxEntries: core.activity.maxEntries
        )

        let display = AppDisplaySnapshot(
            auth: core.auth,
            activeScope: core.workspace.activeScope,
            workspaces: core.workspace.workspaces,
            workspaceState: workspaceState,
            actionState: core.action,
            activityLog: activityLog,
            preferences: core.preferences
        )

        if let uiStore {
            await MainActor.run {
                uiStore.commit(display)
            }
        }
    }
}
