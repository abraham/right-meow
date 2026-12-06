import SwiftUI
import Domain
import GitHubAPI
import Storage
import AI
import AppCore
import UI

@MainActor
@main
struct RightMeowApp: App {
    private let store: AppUIStore
    private let coordinatorBox: AppCoreBridge

    init() {
        let isUITesting = CommandLine.arguments.contains("--uitesting")
        let bridge = AppCoreBridge(isUITesting: isUITesting)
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
    }
}

/// Actor bridging off-main AppCore snapshots through DisplaySnapshotBuilder into @MainActor AppUIStore.
private actor AppCoreBridge {
    private let snapshotBuilder = DisplaySnapshotBuilder()
    private let container: AppContainer
    private var uiStore: AppUIStore?

    init(isUITesting: Bool) {
        let config = AppConfiguration(oauthClientID: "", isUITesting: isUITesting)
        let transport = URLSessionHTTPTransport()
        let githubClient = GitHubClient(transport: transport, clientID: config.oauthClientID)
        let cacheStore = InMemoryGitHubCacheStore()
        let userStateStore = InMemoryUserStateStore()
        let preferencesStore = UserDefaultsPreferencesStore(
            suiteName: isUITesting ? "com.abraham.right-meow.uitesting" : "com.abraham.right-meow"
        )
        let activityStore = InMemoryActivityLogStore()
        let tokenStore = InMemoryTokenStore()
        let urlOpener = SystemURLOpener()
        let clipboard = SystemClipboardCopier()

        self.container = AppContainer(
            configuration: config,
            authClient: githubClient,
            syncClient: githubClient,
            actionClient: githubClient,
            cacheStore: cacheStore,
            userStateStore: userStateStore,
            preferencesStore: preferencesStore,
            activityLogStore: activityStore,
            tokenStore: tokenStore,
            urlOpener: urlOpener,
            clipboardCopier: clipboard,
            aiPipeline: DisabledAIPipeline()
        )
    }

    func start(attaching uiStore: AppUIStore) async {
        self.uiStore = uiStore
        await container.setStateObserver { [weak self] snapshot in
            await self?.publish(snapshot)
        }
        await container.start()
    }

    func forward(_ intent: UIIntent) async {
        let coreIntent: AppIntent = switch intent {
        case .startDeviceSignIn: .startDeviceSignIn
        case .cancelSignIn: .cancelSignIn
        case .signOut: .signOut
        case .selectWorkspace(let scope): .selectWorkspace(scope)
        case .refreshWorkspace: .refreshWorkspace
        case .toggleSidebar: .toggleSidebar
        case .selectActivityFilter(let filter): .selectActivityFilter(filter)
        case .clearActivityLog: .clearActivityLog
        case .skipFocusedTask: .skipFocusedTask
        }
        await container.handle(coreIntent)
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
            maxEntries: core.activity.maxEntries
        )

        let display = AppDisplaySnapshot(
            auth: core.auth,
            activeScope: core.workspace.activeScope,
            workspaces: core.workspace.workspaces,
            workspaceState: workspaceState,
            actionState: core.action,
            activityLog: activityLog
        )

        if let uiStore {
            await MainActor.run {
                uiStore.commit(display)
            }
        }
    }
}
