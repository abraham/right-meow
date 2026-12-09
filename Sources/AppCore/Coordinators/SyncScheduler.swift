import Domain
package import Foundation
package import Storage

/// Clock-driven background sync scheduler honoring macOS foreground/wake debounce,
/// offline/inactive pausing, active Copilot fast-polling, and local snooze expiration wakeups.
package actor SyncScheduler {
    package typealias SleepFunction = @Sendable (TimeInterval) async throws -> Void
    package typealias NowFunction = @Sendable () -> Date

    private static let activeCopilotIntervalSeconds: TimeInterval = 15
    private static let foregroundDebounceSeconds: TimeInterval = 10
    private static let maxBackoffIntervalSeconds: TimeInterval = 900
    private static let maxBackoffExponent = 6

    private let preferencesStore: any PreferencesStore
    private let onBackgroundRefresh: @Sendable () async -> Void
    private let onSnoozeWake: @Sendable () async -> Void
    private let hasActiveCopilotSession: @Sendable () async -> Bool
    private let earliestSnoozeWakeDate: @Sendable () async -> Date?
    private let nextEligibleRefreshDate: @Sendable () async -> Date?
    private let consecutiveSyncFailures: @Sendable () async -> Int
    private let sleep: SleepFunction
    private let now: NowFunction

    private var isAuthenticated = false
    private var isAppActive = true
    private var isSystemAwake = true
    private var isOnline = true
    private var lastRefreshTriggeredAt: Date?
    private var loopTask: Task<Void, Never>?

    package init(
        preferencesStore: any PreferencesStore,
        onBackgroundRefresh: @escaping @Sendable () async -> Void,
        onSnoozeWake: @escaping @Sendable () async -> Void,
        hasActiveCopilotSession: @escaping @Sendable () async -> Bool = { false },
        earliestSnoozeWakeDate: @escaping @Sendable () async -> Date? = { nil },
        nextEligibleRefreshDate: @escaping @Sendable () async -> Date? = { nil },
        consecutiveSyncFailures: @escaping @Sendable () async -> Int = { 0 },
        sleep: @escaping SleepFunction = { seconds in
            try await Task.sleep(for: .seconds(seconds))
        },
        now: @escaping NowFunction = Date.init
    ) {
        self.preferencesStore = preferencesStore
        self.onBackgroundRefresh = onBackgroundRefresh
        self.onSnoozeWake = onSnoozeWake
        self.hasActiveCopilotSession = hasActiveCopilotSession
        self.earliestSnoozeWakeDate = earliestSnoozeWakeDate
        self.nextEligibleRefreshDate = nextEligibleRefreshDate
        self.consecutiveSyncFailures = consecutiveSyncFailures
        self.sleep = sleep
        self.now = now
    }

    package func setAuthenticated(_ authenticated: Bool) {
        assertNotMainThread()
        isAuthenticated = authenticated
        updateLoopState()
    }

    package func handleLifecycle(_ event: AppLifecycleEvent) async {
        assertNotMainThread()
        switch event {
        case .didBecomeActive:
            isAppActive = true
            updateLoopState()
            await triggerDebouncedRefreshIfEligible()

        case .didResignActive:
            isAppActive = false
            updateLoopState()

        case .willSleep:
            isSystemAwake = false
            updateLoopState()

        case .didWakeFromSleep:
            isSystemAwake = true
            updateLoopState()
            await triggerDebouncedRefreshIfEligible()

        case .networkChanged(let online):
            let wasOffline = !isOnline
            isOnline = online
            updateLoopState()
            if online && wasOffline {
                await triggerDebouncedRefreshIfEligible()
            }

        case .willTerminate:
            stop()
        }
    }

    package func stop() {
        assertNotMainThread()
        loopTask?.cancel()
        loopTask = nil
    }

    /// Computes the next wait duration and action (exposed for deterministic unit testing and used by the loop).
    package func nextTickPlan() async -> (delaySeconds: TimeInterval, isSnoozeWakeOnly: Bool) {
        assertNotMainThread()
        let prefs = await preferencesStore.load()
        let baseInterval = min(max(prefs.autoRefreshSeconds, 30), 600)
        let copilotActive = await hasActiveCopilotSession()
        let normalInterval = copilotActive ? min(baseInterval, Self.activeCopilotIntervalSeconds) : baseInterval

        let failures = await consecutiveSyncFailures()
        let backedOffInterval: TimeInterval
        if failures > 0 {
            let exponent = min(failures, Self.maxBackoffExponent)
            backedOffInterval = min(normalInterval * pow(2.0, Double(exponent)), Self.maxBackoffIntervalSeconds)
        } else {
            backedOffInterval = normalInterval
        }

        let current = now()
        let pollInterval: TimeInterval
        if let eligibleDate = await nextEligibleRefreshDate() {
            let untilEligible = max(eligibleDate.timeIntervalSince(current), 0)
            pollInterval = max(backedOffInterval, untilEligible)
        } else {
            pollInterval = backedOffInterval
        }

        if let earliestWake = await earliestSnoozeWakeDate() {
            let untilWake = max(earliestWake.timeIntervalSince(current), 0)
            if untilWake < pollInterval {
                return (untilWake, true)
            }
        }
        return (pollInterval, false)
    }

    /// Executes a single scheduler tick cleanly (useful for deterministic step testing).
    package func runSingleTick() async {
        assertNotMainThread()
        guard canPoll else { return }
        let plan = await nextTickPlan()
        do {
            if plan.delaySeconds > 0 {
                try await sleep(plan.delaySeconds)
            }
        } catch {
            return
        }
        guard canPoll, !Task.isCancelled else { return }
        if plan.isSnoozeWakeOnly {
            await onSnoozeWake()
        } else {
            lastRefreshTriggeredAt = now()
            await onBackgroundRefresh()
        }
    }

    private var canPoll: Bool {
        isAuthenticated && isAppActive && isSystemAwake && isOnline
    }

    private func updateLoopState() {
        if canPoll {
            guard loopTask == nil else { return }
            loopTask = Task { [weak self] in
                await self?.runLoop()
            }
        } else {
            loopTask?.cancel()
            loopTask = nil
        }
    }

    private func runLoop() async {
        while !Task.isCancelled && canPoll {
            await runSingleTick()
        }
    }

    private func triggerDebouncedRefreshIfEligible() async {
        guard canPoll else { return }
        let current = now()
        if let eligibleDate = await nextEligibleRefreshDate(), current < eligibleDate {
            return
        }
        if let last = lastRefreshTriggeredAt,
            current.timeIntervalSince(last) < Self.foregroundDebounceSeconds
        {
            return
        }
        lastRefreshTriggeredAt = current
        await onBackgroundRefresh()
    }
}
