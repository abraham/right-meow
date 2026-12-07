import Foundation
public import AppCore
public import UI
import Domain
import GitHubAPI

/// Actor bridging off-main AppCore snapshots through `DisplaySnapshotMapper` into the `@MainActor` `AppUIStore`,
/// and routing UI intents back into AppCore.
public actor AppCoreBridge {
    private enum BridgeEvent: Sendable {
        case intent(UIIntent)
        case lifecycle(AppLifecycleEvent)
    }

    private let mapper = DisplaySnapshotMapper()
    private let eventStream: AsyncStream<BridgeEvent>
    private let eventContinuation: AsyncStream<BridgeEvent>.Continuation
    private var eventWorkerTask: Task<Void, Never>?
    private var container: AppContainer?
    private var uiStore: AppUIStore?
    private var now: AppDependencies.NowFunction = Date.init

    public init() {
        let (stream, continuation) = AsyncStream.makeStream(of: BridgeEvent.self)
        self.eventStream = stream
        self.eventContinuation = continuation
    }

    /// Intents sent before `start(with:attaching:)` are buffered and handled once the container is ready.
    public nonisolated func enqueue(_ intent: UIIntent) {
        eventContinuation.yield(.intent(intent))
    }

    public nonisolated func enqueueLifecycle(_ event: AppLifecycleEvent) {
        eventContinuation.yield(.lifecycle(event))
    }

    public func start(with dependencies: AppDependencies, attaching uiStore: AppUIStore) async {
        assertNotMainThread()
        guard container == nil else { return }
        self.uiStore = uiStore
        self.now = dependencies.now

        let builtContainer = AppContainerFactory.makeContainer(dependencies: dependencies) { [weak self] trace in
            await self?.forwardAPITrace(trace)
        }
        self.container = builtContainer

        await builtContainer.setStateObserver { [weak self] snapshot in
            await self?.publish(snapshot)
        }
        await builtContainer.start()
        startEventWorker()
    }

    public func shutdown() async {
        eventContinuation.finish()
        eventWorkerTask?.cancel()
        eventWorkerTask = nil
        await container?.shutdown()
    }

    private func startEventWorker() {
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

    private func forwardAPITrace(_ trace: APITraceEvent) async {
        await container?.recordAPITrace(trace)
    }

    private func forward(_ intent: UIIntent) async {
        guard let container else { return }
        switch IntentTranslator.route(for: intent) {
        case .core(let coreIntent):
            await container.handle(coreIntent)

        case .prepareCopilotDelegation(let owner, let repo):
            do {
                let capability = try await container.prepareCopilotDelegation(owner: owner, repo: repo)
                let workspaceRepos = await container.loadWorkspaceRepositories()
                await applyToStore { store in
                    store.applyCopilotCapability(capability)
                    if !workspaceRepos.isEmpty {
                        store.applyCopilotRepositories(workspaceRepos)
                    }
                }
            } catch {
                let message = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
                await applyToStore { store in
                    store.applyCopilotCapabilityError(repoFullName: "\(owner)/\(repo)", message: message)
                }
            }

        case .loadCopilotRepositories:
            let repos = await container.loadWorkspaceRepositories()
            await applyToStore { store in
                store.applyCopilotRepositories(repos)
            }
        }
    }

    private func publish(_ core: AppCoreSnapshot) async {
        assertNotMainThread()
        let display = mapper.displaySnapshot(from: core, now: now())
        await applyToStore { store in
            store.commit(display)
        }
    }

    private func applyToStore(_ update: @MainActor @Sendable (AppUIStore) -> Void) async {
        guard let uiStore else { return }
        await MainActor.run {
            update(uiStore)
        }
    }
}
