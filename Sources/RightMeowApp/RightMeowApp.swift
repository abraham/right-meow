import AppKit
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

/// Observes macOS application & wake notifications and forwards them to `AppCoreBridge`.
@MainActor
final class AppLifecycleMonitor {
    private var appObservers: [any NSObjectProtocol] = []
    private var workspaceObservers: [any NSObjectProtocol] = []

    init(onLifecycle: @escaping @Sendable (AppLifecycleEvent) -> Void) {
        let defaultCenter = NotificationCenter.default
        appObservers.append(
            defaultCenter.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                onLifecycle(.didBecomeActive)
            }
        )
        appObservers.append(
            defaultCenter.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
                onLifecycle(.didResignActive)
            }
        )
        appObservers.append(
            defaultCenter.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                onLifecycle(.willTerminate)
            }
        )

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            workspaceCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                onLifecycle(.didWakeFromSleep)
            }
        )
    }

    isolated deinit {
        let defaultCenter = NotificationCenter.default
        for observer in appObservers {
            defaultCenter.removeObserver(observer)
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
    }
}

@MainActor
struct RightMeowApp: App {
    private let store: AppUIStore
    private let coordinatorBox: AppCoreBridge
    private let lifecycleMonitor: AppLifecycleMonitor

    init() {
        let options = UITestingLaunchOptions.parse(arguments: CommandLine.arguments)
        let bridge = AppCoreBridge(launchOptions: options)
        let uiStore = AppUIStore { intent in
            bridge.enqueue(intent)
        }
        self.coordinatorBox = bridge
        self.store = uiStore
        self.lifecycleMonitor = AppLifecycleMonitor { event in
            bridge.enqueueLifecycle(event)
        }

        Task.detached(priority: .userInitiated) {
            await bridge.start(attaching: uiStore)
        }
    }

    var body: some Scene {
        Window("Right Meow", id: "main") {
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
                .disabled(!store.isSignedIn)

                Button("Refresh Workspace") {
                    store.send(.refreshWorkspace)
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!store.isSignedIn)

                Button("Toggle Activity Log") {
                    store.send(.toggleSidebar)
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(!store.isSignedIn)
            }
        }

        Settings {
            SettingsView(store: store)
        }
    }
}

/// Actor bridging off-main AppCore snapshots through DisplaySnapshotBuilder into @MainActor AppUIStore.
actor AppCoreBridge {
    private enum BridgeEvent: Sendable {
        case intent(UIIntent)
        case lifecycle(AppLifecycleEvent)
    }

    private let snapshotBuilder = DisplaySnapshotBuilder()
    private let launchOptions: UITestingLaunchOptions
    private let eventStream: AsyncStream<BridgeEvent>
    private let eventContinuation: AsyncStream<BridgeEvent>.Continuation
    private var eventWorkerTask: Task<Void, Never>?
    private var container: AppContainer?
    private var uiStore: AppUIStore?
    private var fixedDate: Date?

    init(launchOptions: UITestingLaunchOptions) {
        self.launchOptions = launchOptions
        let (stream, continuation) = AsyncStream.makeStream(of: BridgeEvent.self)
        self.eventStream = stream
        self.eventContinuation = continuation
    }

    nonisolated func enqueue(_ intent: UIIntent) {
        eventContinuation.yield(.intent(intent))
    }

    nonisolated func enqueueLifecycle(_ event: AppLifecycleEvent) {
        eventContinuation.yield(.lifecycle(event))
    }

    private func startIntentWorker() {
        guard eventWorkerTask == nil else { return }
        let stream = eventStream
        eventWorkerTask = Task.detached(priority: .userInitiated) { [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { break }
                switch event {
                case .intent(let intent):
                    await self.forward(intent)
                case .lifecycle(let lifecycleEvent):
                    await self.handleLifecycle(lifecycleEvent)
                }
            }
        }
    }

    private func handleLifecycle(_ event: AppLifecycleEvent) async {
        await container?.handleLifecycle(event)
        if event == .willTerminate {
            await shutdown()
        }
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
            startIntentWorker()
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
        startIntentWorker()
    }

    func shutdown() async {
        eventContinuation.finish()
        eventWorkerTask?.cancel()
        eventWorkerTask = nil
        await container?.shutdown()
    }

    private func forwardAPITrace(_ trace: APITraceEvent) async {
        await container?.recordAPITrace(trace)
    }

    func forward(_ intent: UIIntent) async {
        guard let container else { return }
        switch intent {
        case .prepareCopilotDelegation(let owner, let repo):
            let repoFullName = "\(owner)/\(repo)"
            let targetStore = uiStore
            do {
                let capability = try await container.prepareCopilotDelegation(owner: owner, repo: repo)
                let workspaceRepos = await container.loadWorkspaceRepositories()
                if let targetStore {
                    await MainActor.run {
                        targetStore.applyCopilotCapability(capability)
                        if !workspaceRepos.isEmpty {
                            targetStore.applyCopilotRepositories(workspaceRepos)
                        }
                    }
                }
            } catch {
                let message = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
                if let targetStore {
                    await MainActor.run {
                        targetStore.applyCopilotCapabilityError(repoFullName: repoFullName, message: message)
                    }
                }
            }
            return

        case .loadCopilotRepositories:
            let repos = await container.loadWorkspaceRepositories()
            if let targetStore = uiStore {
                await MainActor.run {
                    targetStore.applyCopilotRepositories(repos)
                }
            }
            return

        default:
            break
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
        case .prepareCopilotDelegation, .loadCopilotRepositories:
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
        case .resetActionState:
            .resetActionState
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

    private static func mapFocusedDetail(_ detail: FocusedTaskDetailCore?) -> FocusedTaskDetailInput? {
        guard let detail else { return nil }
        return FocusedTaskDetailInput(
            headRefName: detail.headRefName,
            baseRefName: detail.baseRefName,
            failingCheckNames: detail.failingCheckNames,
            latestCommentAuthor: detail.latestCommentAuthor,
            latestCommentBody: detail.latestCommentBody,
            latestCommentUpdatedAt: detail.latestCommentUpdatedAt,
            bodyMarkdown: detail.bodyMarkdown
        )
    }

    private func publish(_ core: AppCoreSnapshot) async {
        assertNotMainThread()
        let now = fixedDate ?? Date()
        let detailInput = Self.mapFocusedDetail(core.workspace.focusedDetail)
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
                    snoozedCount: queue.snoozedCount,
                    focusedDetail: detailInput,
                    now: now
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
                        snoozedCount: $0.snoozedCount,
                        focusedDetail: detailInput,
                        now: now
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

        let snoozedInputs = core.snoozedTasks.map {
            SnoozedTaskInput(
                id: $0.canonicalID,
                title: $0.title,
                scopeTitle: $0.scope.displayTitle,
                snoozedUntil: $0.snoozedUntil
            )
        }
        let snoozedItems = snapshotBuilder.buildSnoozedItems(snoozedInputs, now: now)

        let display = AppDisplaySnapshot(
            auth: core.auth,
            activeScope: core.workspace.activeScope,
            workspaces: core.workspace.workspaces,
            workspaceState: workspaceState,
            actionState: core.action,
            activityLog: activityLog,
            preferences: core.preferences,
            snoozedItems: snoozedItems
        )

        if let uiStore {
            await MainActor.run {
                uiStore.commit(display)
            }
        }
    }
}
