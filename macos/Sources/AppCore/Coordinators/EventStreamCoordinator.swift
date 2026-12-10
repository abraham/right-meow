package import Domain
package import Foundation
package import GitHubAPI
import Storage

/// Background actor managing live GitHub Event Streams SSE subscriptions for up to `maxConcurrentStreams`
/// open pull requests in the active workspace (focused #1 PR first, then top queued PRs).
///
/// All network I/O, SSE parsing, idle watchdogs, reconnect backoffs, event debouncing, and LRU subscription
/// cleanup execute off the main thread at `.utility` priority. Heartbeats never emit state snapshots to UI.
package actor EventStreamCoordinator {
    package typealias SleepFunction = @Sendable (TimeInterval) async throws -> Void
    package typealias NowFunction = @Sendable () -> Date
    package typealias Observer = @Sendable (EventStreamsCoreState) async -> Void
    /// `eventTypes` are every event coalesced into this refresh by the debounce.
    package typealias RefreshPullRequestHandler =
        @Sendable (
            _ owner: String, _ repo: String, _ number: Int, _ canonicalID: TaskCanonicalID,
            _ eventTypes: Set<GitHubEventType>
        ) async -> Void

    package static let defaultMaxConcurrentStreams = 5
    package static let defaultMaxCachedSubscriptions = 10
    package static let defaultIdleTimeoutSeconds: TimeInterval = 45
    package static let defaultEventDebounceSeconds: TimeInterval = 1.0
    static let minReconnectDelaySeconds: TimeInterval = 1.0
    static let maxReconnectDelaySeconds: TimeInterval = 30.0

    struct StreamTarget: Equatable, Sendable {
        let id: TaskCanonicalID
        let repoOwner: String
        let repoName: String
        let prNumber: Int
        let title: String
        let url: URL
        let isFocusedTask: Bool

        var repositoryFullName: String { "\(repoOwner)/\(repoName)" }
    }

    struct CachedSubscription: Sendable {
        let id: String
        let expiresAt: Date
        var lastUsedAt: Date
        let createdByUs: Bool
    }

    struct ActiveStreamEntry {
        var target: StreamTarget
        var state: ActiveEventStream
        var task: Task<Void, Never>
        var generation: UInt64
    }

    let client: (any GitHubEventStreamProviding)?
    let maxConcurrentStreams: Int
    let maxCachedSubscriptions: Int
    let idleTimeoutSeconds: TimeInterval
    let eventDebounceSeconds: TimeInterval
    let onPullRequestRefresh: RefreshPullRequestHandler
    let onUnauthorized: @Sendable (AuthFailureReason) async -> Void
    let onActivityEntry: @Sendable (ActivityEntry) async -> Void
    let sleep: SleepFunction
    let now: NowFunction
    let jitterFactor: @Sendable () -> Double

    var observer: Observer
    var availability: EventStreamAvailability = .unknown
    var isAuthenticated = false
    var isAppActive = true
    var isSystemAwake = true
    var isOnline = true
    var isUserEnabled = true
    var limitReached = false

    var desiredTargets: [StreamTarget] = []
    var activeStreams: [TaskCanonicalID: ActiveStreamEntry] = [:]
    var cachedSubscriptions: [TaskCanonicalID: CachedSubscription] = [:]
    var debounceTasks: [TaskCanonicalID: Task<Void, Never>] = [:]
    var pendingEventTypes: [TaskCanonicalID: Set<GitHubEventType>] = [:]
    var probeTask: Task<Void, Never>?
    var cleanupTasks: [UUID: Task<Void, Never>] = [:]
    var nextGeneration: UInt64 = 0
    var lastPublishedState: EventStreamsCoreState?

    package init(
        client: (any GitHubEventStreamProviding)?,
        maxConcurrentStreams: Int = defaultMaxConcurrentStreams,
        maxCachedSubscriptions: Int = defaultMaxCachedSubscriptions,
        idleTimeoutSeconds: TimeInterval = defaultIdleTimeoutSeconds,
        eventDebounceSeconds: TimeInterval = defaultEventDebounceSeconds,
        onPullRequestRefresh: @escaping RefreshPullRequestHandler,
        onUnauthorized: @escaping @Sendable (AuthFailureReason) async -> Void = { _ in },
        onActivityEntry: @escaping @Sendable (ActivityEntry) async -> Void = { _ in },
        sleep: @escaping SleepFunction = { seconds in
            try await Task.sleep(for: .seconds(seconds))
        },
        now: @escaping NowFunction = Date.init,
        jitterFactor: @escaping @Sendable () -> Double = { Double.random(in: 0...0.5) },
        observer: @escaping Observer = { _ in }
    ) {
        self.client = client
        self.maxConcurrentStreams = max(maxConcurrentStreams, 1)
        self.maxCachedSubscriptions = max(maxCachedSubscriptions, maxConcurrentStreams)
        self.idleTimeoutSeconds = idleTimeoutSeconds
        self.eventDebounceSeconds = eventDebounceSeconds
        self.onPullRequestRefresh = onPullRequestRefresh
        self.onUnauthorized = onUnauthorized
        self.onActivityEntry = onActivityEntry
        self.sleep = sleep
        self.now = now
        self.jitterFactor = jitterFactor
        self.observer = observer
    }

    package func setObserver(_ observer: @escaping Observer) {
        self.observer = observer
    }

    /// PRs whose stream is connected, so their events (not polling) keep volatile fields fresh.
    package func connectedTaskIDs() -> Set<TaskCanonicalID> {
        assertNotMainThread()
        return Set(activeStreams.filter { $0.value.state.connectionState.isConnected }.keys)
    }

    package func currentState() -> EventStreamsCoreState {
        assertNotMainThread()
        return buildSnapshot()
    }

    // MARK: - Auth, Preferences, and Lifecycle

    package func setAuthenticated(_ authenticated: Bool, userEnabled: Bool) async {
        assertNotMainThread()
        isUserEnabled = userEnabled
        if authenticated {
            isAuthenticated = true
            limitReached = false
            await reconcileOrProbe()
        } else {
            isAuthenticated = false
            await cancelAllStreams()
            await publishStateIfChanged()
        }
    }

    package func setUserEnabled(_ enabled: Bool) async {
        assertNotMainThread()
        guard isUserEnabled != enabled else { return }
        isUserEnabled = enabled
        if enabled {
            limitReached = false
            await reconcileOrProbe()
        } else {
            await cancelAllStreams()
            await publishStateIfChanged()
        }
    }

    package func handleLifecycle(_ event: AppLifecycleEvent) async {
        assertNotMainThread()
        switch event {
        case .didBecomeActive:
            isAppActive = true
            await reconcileOrProbe()

        case .didResignActive:
            isAppActive = false
            await cancelAllStreams()
            await publishStateIfChanged()

        case .willSleep:
            isSystemAwake = false
            await cancelAllStreams()
            await publishStateIfChanged()

        case .didWakeFromSleep:
            isSystemAwake = true
            // Recycle any surviving sockets in case sleep occurred without a prior `.willSleep`
            // (so half-open pre-sleep TCP connections are never reused), then reconnect only if active & online.
            if !activeStreams.isEmpty {
                await cancelAllStreams()
            }
            await reconcileOrProbe()

        case .networkChanged(let online):
            let wasOnline = isOnline
            isOnline = online
            if online {
                if !wasOnline {
                    await reconcileOrProbe()
                }
            } else {
                await cancelAllStreams()
                await publishStateIfChanged()
            }

        case .willTerminate:
            await shutdownAndCleanup()
        }
    }

    /// Updates the ranked queue of candidate PRs and reconciles active SSE connections.
    /// Keeps existing streams open when only metadata/order changes; starts streams for new top-N PRs
    /// and closes streams for evicted PRs (applying LRU subscription cleanup beyond `maxCachedSubscriptions`).
    package func updateTargets(from queue: FocusQueueState?) async {
        assertNotMainThread()
        let focusedID = queue?.focusedTask?.id
        var nextTargets: [StreamTarget] = []
        if let queue {
            for ranked in queue.rankedTasks {
                let item = ranked.item
                guard item.kind == .pullRequest, item.isOpen, let number = item.number else { continue }
                nextTargets.append(
                    StreamTarget(
                        id: item.canonicalID,
                        repoOwner: item.repoOwner,
                        repoName: item.repoName,
                        prNumber: number,
                        title: item.title,
                        url: item.url,
                        isFocusedTask: item.canonicalID == focusedID
                    )
                )
                if nextTargets.count >= maxConcurrentStreams {
                    break
                }
            }
        }
        desiredTargets = nextTargets
        await reconcileOrProbe()
    }

    /// Stops all streams, closes open SSE connections first, then deletes Right Meow-created subscriptions
    /// and resets availability (used on sign-out and account switches).
    package func resetForSignOutOrAccountSwitch() async {
        assertNotMainThread()
        isAuthenticated = false
        desiredTargets = []
        availability = .unknown
        limitReached = false
        await stopAndDeleteOwnedSubscriptions()
        await publishStateIfChanged()
    }

    /// Graceful termination cleanup: cancels active streams (closing sockets before deleting owned subscriptions).
    package func shutdownAndCleanup() async {
        assertNotMainThread()
        desiredTargets = []
        await stopAndDeleteOwnedSubscriptions()
    }

    // MARK: - Probe & Reconciliation

    func reconcileOrProbe() async {
        guard canRunStreams else {
            await cancelAllStreams()
            await publishStateIfChanged()
            return
        }
        guard client != nil else {
            availability = .unsupportedHost
            await publishStateIfChanged()
            return
        }

        switch availability {
        case .available:
            await reconcileActiveStreams()
            await publishStateIfChanged()

        case .previewNotEnabled, .unsupportedHost:
            await cancelAllStreams()
            await publishStateIfChanged()

        case .disabled:
            availability = .unknown
            scheduleAvailabilityProbe()
            await publishStateIfChanged()

        case .unknown:
            scheduleAvailabilityProbe()
            await publishStateIfChanged()
        }
    }

    var canRunStreams: Bool {
        isAuthenticated && isAppActive && isSystemAwake && isOnline && isUserEnabled
    }

    var currentPauseReason: EventStreamPauseReason? {
        if !isUserEnabled {
            return .disabledByUser
        }
        if !isAuthenticated {
            return .unauthenticated
        }
        if !isOnline {
            return .offline
        }
        if !isAppActive || !isSystemAwake {
            return .inactive
        }
        return nil
    }

    private func scheduleAvailabilityProbe() {
        guard probeTask == nil, let client else { return }
        probeTask = Task.detached(priority: .utility) { [weak self] in
            await self?.runAvailabilityProbe(client: client)
        }
    }

    private func runAvailabilityProbe(client: any GitHubEventStreamProviding) async {
        defer { probeTask = nil }
        do {
            let detected = try await client.checkAvailability()
            guard !Task.isCancelled else { return }
            availability = detected
            if detected == .previewNotEnabled || detected == .unsupportedHost {
                let message =
                    detected == .previewNotEnabled
                    ? "GitHub Event Streams preview not enabled for this account; using periodic polling"
                    : "GitHub Event Streams unavailable for this host; using periodic polling"
                await onActivityEntry(
                    ActivityEntry(
                        timestamp: now(),
                        category: .api,
                        summary: message,
                        endpointOrAction: "GET /event-subscriptions (probe)",
                        outcome: .ok
                    )
                )
            }
            await reconcileOrProbe()
        } catch is CancellationError {
            return
        } catch let apiError as GitHubAPIError {
            if case .unauthorized = apiError {
                await handleUnauthorizedFromStream()
            }
            await publishStateIfChanged()
        } catch {
            // Keep availability `.unknown` on transient probe errors so next foreground/sync retries cleanly.
            await publishStateIfChanged()
        }
    }

    private func reconcileActiveStreams() async {
        while canRunStreams, availability == .available {
            let desiredByID = Dictionary(uniqueKeysWithValues: desiredTargets.map { ($0.id, $0) })

            // 1. Cancel evicted streams first (closing SSE sockets before any LRU subscription DELETE).
            var evictedTasks: [Task<Void, Never>] = []
            for id in Array(activeStreams.keys) where desiredByID[id] == nil {
                if let entry = activeStreams.removeValue(forKey: id) {
                    entry.task.cancel()
                    evictedTasks.append(entry.task)
                }
                debounceTasks.removeValue(forKey: id)?.cancel()
            }
            if !evictedTasks.isEmpty {
                for task in evictedTasks {
                    await task.value
                }
                // Re-validate `canRunStreams`, `availability`, and `desiredTargets` after suspension
                // so a pause, sign-out, or newer target list arriving mid-eviction is honored.
                continue
            }

            // 2. Update metadata on kept streams or launch new supervision loops for newly targeted PRs.
            let timestamp = now()
            for target in desiredTargets {
                if var existing = activeStreams[target.id] {
                    existing.target = target
                    existing.state = ActiveEventStream(
                        id: target.id,
                        repositoryFullName: target.repositoryFullName,
                        prNumber: target.prNumber,
                        title: target.title,
                        url: target.url,
                        subscriptionID: existing.state.subscriptionID,
                        eventTypes: existing.state.eventTypes,
                        connectionState: existing.state.connectionState,
                        connectedAt: existing.state.connectedAt,
                        expiresAt: existing.state.expiresAt,
                        lastEventAt: existing.state.lastEventAt,
                        lastEventType: existing.state.lastEventType,
                        isFocusedTask: target.isFocusedTask
                    )
                    activeStreams[target.id] = existing
                    if var cached = cachedSubscriptions[target.id] {
                        cached.lastUsedAt = timestamp
                        cachedSubscriptions[target.id] = cached
                    }
                } else {
                    startStream(for: target)
                }
            }

            // 3. Enforce LRU cap on cached inactive subscriptions to protect the shared 100-subscription quota.
            evictLRUInactiveSubscriptions()
            return
        }
    }

    private func startStream(for target: StreamTarget) {
        guard let client else { return }
        nextGeneration &+= 1
        let generation = nextGeneration
        let cached = cachedSubscriptions[target.id]
        let initial = ActiveEventStream(
            id: target.id,
            repositoryFullName: target.repositoryFullName,
            prNumber: target.prNumber,
            title: target.title,
            url: target.url,
            subscriptionID: cached?.id,
            eventTypes: GitHubEventType.allPullRequestEvents,
            connectionState: .connecting,
            expiresAt: cached?.expiresAt,
            isFocusedTask: target.isFocusedTask
        )
        let task: Task<Void, Never> = Task.detached(priority: .utility) { [weak self] in
            await self?.runStreamSupervisionLoop(target: target, generation: generation, client: client)
        }
        activeStreams[target.id] = ActiveStreamEntry(
            target: target,
            state: initial,
            task: task,
            generation: generation
        )
    }

    func cancelAllStreams(excludingGeneration: UInt64? = nil) async {
        probeTask?.cancel()
        probeTask = nil
        let entries = Array(activeStreams.values)
        activeStreams.removeAll()
        for entry in entries {
            entry.task.cancel()
        }
        for debounce in debounceTasks.values {
            debounce.cancel()
        }
        debounceTasks.removeAll()
        pendingEventTypes.removeAll()
        for entry in entries where entry.generation != excludingGeneration {
            await entry.task.value
        }
    }

    func evictLRUInactiveSubscriptions() {
        guard cachedSubscriptions.count > maxCachedSubscriptions else { return }
        let activeIDs = Set(activeStreams.keys)
        let inactive =
            cachedSubscriptions
            .filter { !activeIDs.contains($0.key) }
            .sorted { lhs, rhs in
                if lhs.value.lastUsedAt != rhs.value.lastUsedAt {
                    return lhs.value.lastUsedAt < rhs.value.lastUsedAt
                }
                return lhs.key < rhs.key
            }

        let overflow = cachedSubscriptions.count - maxCachedSubscriptions
        guard overflow > 0 else { return }

        var idsToDelete: [String] = []
        for (canonicalID, sub) in inactive.prefix(overflow) {
            cachedSubscriptions.removeValue(forKey: canonicalID)
            if sub.createdByUs {
                idsToDelete.append(sub.id)
            }
        }
        guard !idsToDelete.isEmpty, let client else { return }
        let cleanupID = UUID()
        let cleanup = Task.detached(priority: .utility) { [weak self] in
            for subscriptionID in idsToDelete {
                try? await client.deleteSubscription(id: subscriptionID)
            }
            await self?.finishCleanupTask(id: cleanupID)
        }
        cleanupTasks[cleanupID] = cleanup
    }

    private func finishCleanupTask(id: UUID) {
        cleanupTasks.removeValue(forKey: id)
    }

    private func stopAndDeleteOwnedSubscriptions() async {
        // Close every SSE stream before issuing any DELETE (GitHub DELETE does not close open streams).
        await cancelAllStreams()
        let pendingCleanups = Array(cleanupTasks.values)
        cleanupTasks.removeAll()
        for task in pendingCleanups {
            await task.value
        }

        let ownedIDs = cachedSubscriptions.values
            .filter(\.createdByUs)
            .map(\.id)
        cachedSubscriptions.removeAll()
        guard !ownedIDs.isEmpty, let client else { return }

        await withTaskGroup(of: Void.self) { group in
            for subscriptionID in ownedIDs {
                group.addTask(priority: .utility) {
                    try? await client.deleteSubscription(id: subscriptionID)
                }
            }
        }
    }

    func buildSnapshot() -> EventStreamsCoreState {
        let effectiveAvailability: EventStreamAvailability =
            if !isUserEnabled {
                .disabled
            } else {
                availability
            }
        let orderedStreams: [ActiveEventStream] = desiredTargets.compactMap { target in
            activeStreams[target.id]?.state
        }
        return EventStreamsCoreState(
            availability: effectiveAvailability,
            maxConcurrentStreams: maxConcurrentStreams,
            streams: orderedStreams,
            pauseReason: currentPauseReason,
            limitReached: limitReached
        )
    }

    func publishStateIfChanged() async {
        let next = buildSnapshot()
        guard next != lastPublishedState else { return }
        lastPublishedState = next
        await observer(next)
    }
}
