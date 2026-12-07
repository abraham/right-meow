import AppKit
import SwiftUI
import AppCore
import UI
import AppComposition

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
        let bridge = AppCoreBridge()
        let uiStore = AppUIStore { intent in
            bridge.enqueue(intent)
        }
        self.coordinatorBox = bridge
        self.store = uiStore
        self.lifecycleMonitor = AppLifecycleMonitor { event in
            bridge.enqueueLifecycle(event)
        }

        Task.detached(priority: .userInitiated) {
            let dependencies = await AppDependencies.forLaunch(options)
            await bridge.start(with: dependencies, attaching: uiStore)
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

extension AppDependencies {
    /// Production dependencies, or seeded offline fixtures when launched with `--uitesting`.
    @concurrent
    static func forLaunch(_ options: UITestingLaunchOptions) async -> AppDependencies {
        guard options.isUITesting else {
            return .production()
        }
        let seeded = await UITestingFixtureSeeder.makeContext(for: options.scenario ?? .authenticatedFocus)
        return seeded.makeDependencies()
    }
}
