package import AppCore
import Domain
import Foundation
import GitHubAPI
package import UI

/// Actor bridging off-main AppCore snapshots through `DisplaySnapshotMapper` into the `@MainActor` `AppUIStore`,
/// and routing UI intents back into AppCore.
package actor AppCoreBridge {
    package typealias DependencyFactory = @Sendable () async throws -> AppDependencies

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
    private var makeDependencies: DependencyFactory?
    private var isStarting = false
    /// False until `AppContainer.start()` finishes; intents are buffered until then.
    private var isReady = false
    private var pendingIntents: [UIIntent] = []

    package init() {
        let (stream, continuation) = AsyncStream.makeStream(of: BridgeEvent.self)
        self.eventStream = stream
        self.eventContinuation = continuation
    }

    /// Intents sent before the container is ready are buffered and handled once startup succeeds.
    package nonisolated func enqueue(_ intent: UIIntent) {
        eventContinuation.yield(.intent(intent))
    }

    package nonisolated func enqueueLifecycle(_ event: AppLifecycleEvent) {
        eventContinuation.yield(.lifecycle(event))
    }

    /// Builds dependencies and starts AppCore. If `makeDependencies` throws (e.g. local storage can't be opened),
    /// the UI shows a recovery screen and `UIIntent.retryStartup` calls it again.
    package func start(attaching uiStore: AppUIStore, makeDependencies: @escaping DependencyFactory) async {
        assertNotMainThread()
        guard self.makeDependencies == nil else { return }
        self.uiStore = uiStore
        self.makeDependencies = makeDependencies
        startEventWorker()
        await attemptStartup()
    }

    private func attemptStartup() async {
        guard container == nil, !isStarting, let makeDependencies else { return }
        isStarting = true
        defer { isStarting = false }

        let dependencies: AppDependencies
        do {
            dependencies = try await makeDependencies()
        } catch {
            let failure = StartupFailureDisplay(error)
            await applyToStore { store in
                store.presentStartupFailure(failure)
            }
            return
        }
        await applyToStore { store in
            store.presentStartupFailure(nil)
        }

        now = dependencies.now
        let builtContainer = AppContainerFactory.makeContainer(dependencies: dependencies) { [weak self] trace in
            await self?.forwardAPITrace(trace)
        }
        container = builtContainer
        await builtContainer.setStateObserver { [weak self] snapshot in
            await self?.publish(snapshot)
        }
        await builtContainer.start()

        // Intents that arrive while draining are appended and drained in order before going live.
        while !pendingIntents.isEmpty {
            await dispatch(IntentTranslator.route(for: pendingIntents.removeFirst()), to: builtContainer)
        }
        isReady = true
    }

    package func shutdown() async {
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
        if isReady {
            await container?.handleLifecycle(event)
        }
        if event == .willTerminate {
            await shutdown()
        }
    }

    private func forwardAPITrace(_ trace: APITraceEvent) async {
        await container?.recordAPITrace(trace)
    }

    private func forward(_ intent: UIIntent) async {
        let route = IntentTranslator.route(for: intent)
        if route == .retryStartup {
            await attemptStartup()
            return
        }
        guard isReady, let container else {
            pendingIntents.append(intent)
            return
        }
        await dispatch(route, to: container)
    }

    private func dispatch(_ route: IntentRoute, to container: AppContainer) async {
        switch route {
        case .retryStartup:
            break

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

        case .preparePullRequestMerge(let taskID, let owner, let repo, let number):
            do {
                let options = try await container.preparePullRequestMerge(owner: owner, repo: repo, number: number)
                await applyToStore { store in
                    store.applyMergeOptions(options, for: taskID)
                }
            } catch {
                let message = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
                await applyToStore { store in
                    store.applyMergeOptionsError(message, for: taskID)
                }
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
