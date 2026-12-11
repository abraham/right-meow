import AppComposition
import AppCore
import AppKit
import Network
import SwiftUI
import UI

@main
enum RightMeowMain {
    @MainActor
    static func main() {
        #if UITesting
            let options = UITestingLaunchOptions.parse(arguments: CommandLine.arguments)
            if options.isUITesting && options.smokeVerify {
                UITestingSmokeDriver.runAndExit(options: options)
            }
        #endif
        RightMeowApp.main()
    }
}

/// Handles graceful macOS quit so `AppCoreBridge.shutdown()` can close SSE sockets and delete
/// Right Meow-created Event Streams subscriptions before the process exits.
@MainActor
final class RightMeowAppDelegate: NSObject, NSApplicationDelegate {
    private static let terminationTimeoutSeconds: TimeInterval = 2.0

    var onTerminate: (@Sendable () async -> Void)?
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.applyDevelopmentDockIconIfNeeded()
    }

    /// Packaged `.app` bundles get their icon from `Info.plist` (`CFBundleIconFile`).
    /// When launched directly via `swift run` / `make run`, load `AppIcon.icns` from the
    /// adjacent SwiftPM resource bundle so the Dock and switcher show the app icon.
    private static func applyDevelopmentDockIconIfNeeded() {
        guard Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") == nil else {
            return
        }
        let resourceBundleURL = Bundle.main.bundleURL.appendingPathComponent("RightMeow_RightMeowApp.bundle")
        guard let resourceBundle = Bundle(url: resourceBundleURL),
            let iconURL = resourceBundle.url(forResource: "AppIcon", withExtension: "icns"),
            let icon = NSImage(contentsOf: iconURL)
        else {
            return
        }
        NSApplication.shared.applicationIconImage = icon
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating, let onTerminate else {
            return .terminateNow
        }
        isTerminating = true

        Task.detached(priority: .userInitiated) {
            await Self.runWithTimeout(seconds: Self.terminationTimeoutSeconds, operation: onTerminate)
            await MainActor.run {
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    private static func runWithTimeout(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async -> Void
    ) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await operation()
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
            }
            await group.next()
            group.cancelAll()
        }
    }
}

/// Observes macOS application, system/display sleep, screen-lock session, and `NWPathMonitor`
/// network reachability transitions and forwards them to `AppCoreBridge`.
@MainActor
final class AppLifecycleMonitor {
    private let onLifecycle: @Sendable (AppLifecycleEvent) -> Void
    private var appObservers: [any NSObjectProtocol] = []
    private var workspaceObservers: [any NSObjectProtocol] = []
    private let pathMonitor = NWPathMonitor()
    private let networkQueue = DispatchQueue(label: "com.abraham.right-meow.network-monitor", qos: .utility)

    private var isSystemSleeping = false
    private var isDisplayAsleep = false
    private var isSessionInactive = false
    private var wasAwake = true
    private var lastKnownOnline: Bool?

    init(onLifecycle: @escaping @Sendable (AppLifecycleEvent) -> Void) {
        self.onLifecycle = onLifecycle

        let defaultCenter = NotificationCenter.default
        appObservers.append(
            defaultCenter.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) {
                _ in
                onLifecycle(.didBecomeActive)
            }
        )
        appObservers.append(
            defaultCenter.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) {
                _ in
                onLifecycle(.didResignActive)
            }
        )
        appObservers.append(
            defaultCenter.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main)
            { _ in
                MainActor.assumeIsolated {
                    if !NSApplication.shared.isActive {
                        onLifecycle(.didResignActive)
                    }
                }
            }
        )

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            workspaceCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isSystemSleeping = true
                    self?.updateSleepState()
                }
            }
        )
        workspaceObservers.append(
            workspaceCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isSystemSleeping = false
                    self?.updateSleepState(forceWakeIfAwake: true)
                }
            }
        )
        workspaceObservers.append(
            workspaceCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isDisplayAsleep = true
                    self?.updateSleepState()
                }
            }
        )
        workspaceObservers.append(
            workspaceCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isDisplayAsleep = false
                    self?.updateSleepState()
                }
            }
        )
        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isSessionInactive = true
                    self?.updateSleepState()
                }
            }
        )
        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isSessionInactive = false
                    self?.updateSleepState()
                }
            }
        )

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.handleNetworkChange(isOnline: online)
            }
        }
        pathMonitor.start(queue: networkQueue)
    }

    isolated deinit {
        pathMonitor.cancel()
        let defaultCenter = NotificationCenter.default
        for observer in appObservers {
            defaultCenter.removeObserver(observer)
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
    }

    private var isAwake: Bool {
        !isSystemSleeping && !isDisplayAsleep && !isSessionInactive
    }

    private func updateSleepState(forceWakeIfAwake: Bool = false) {
        let currentlyAwake = isAwake
        if currentlyAwake != wasAwake {
            wasAwake = currentlyAwake
            onLifecycle(currentlyAwake ? .didWakeFromSleep : .willSleep)
        } else if forceWakeIfAwake && currentlyAwake {
            onLifecycle(.didWakeFromSleep)
        }
    }

    private func handleNetworkChange(isOnline: Bool) {
        if let lastKnownOnline, lastKnownOnline == isOnline {
            return
        }
        let isInitialUpdate = lastKnownOnline == nil
        lastKnownOnline = isOnline
        // Coordinators default to online; emit immediately if launching offline, and always emit transitions.
        if !isInitialUpdate || !isOnline {
            onLifecycle(.networkChanged(isOnline: isOnline))
        }
    }
}

@MainActor
struct RightMeowApp: App {
    @NSApplicationDelegateAdaptor(RightMeowAppDelegate.self) private var appDelegate

    private let store: AppUIStore
    private let coordinatorBox: AppCoreBridge
    private let lifecycleMonitor: AppLifecycleMonitor

    init() {
        let bridge = AppCoreBridge()
        let uiStore = AppUIStore { intent in
            bridge.enqueue(intent)
        }
        self.coordinatorBox = bridge
        self.store = uiStore
        self.lifecycleMonitor = AppLifecycleMonitor { event in
            bridge.enqueueLifecycle(event)
        }
        appDelegate.onTerminate = {
            await bridge.shutdown()
        }

        #if UITesting
            let options = UITestingLaunchOptions.parse(arguments: CommandLine.arguments)
            let makeDependencies: AppCoreBridge.DependencyFactory = { try await AppDependencies.forLaunch(options) }
        #else
            // Release builds contain no `--uitesting` fixtures and always use real storage and GitHub.
            let makeDependencies: AppCoreBridge.DependencyFactory = { try AppDependencies.production() }
        #endif
        Task.detached(priority: .userInitiated) {
            await bridge.start(attaching: uiStore, makeDependencies: makeDependencies)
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
