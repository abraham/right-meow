import Domain
package import Foundation
package import Storage

/// What the next scheduler tick does.
package enum SyncTickAction: Equatable, Sendable {
    /// Discovery + hydration + REST sources.
    case fullSync
    /// Re-hydrates only nodes whose volatile or slow-metadata TTL is due (docs/github-fetch-redesign.md §7).
    case volatileRefresh
    /// Re-ranks locally because a snooze expired.
    case snoozeWake
}

package struct SyncTickPlan: Equatable, Sendable {
    package let delaySeconds: TimeInterval
    package let action: SyncTickAction

    package init(delaySeconds: TimeInterval, action: SyncTickAction) {
        self.delaySeconds = delaySeconds
        self.action = action
    }

    package var isSnoozeWakeOnly: Bool { action == .snoozeWake }
}

/// Clock-driven background sync scheduler honoring macOS foreground/wake debounce,
/// offline/inactive pausing, active Copilot fast-polling, volatile-tier TTLs between full syncs,
/// and local snooze expiration wakeups.
package actor SyncScheduler {
    package typealias SleepFunction = @Sendable (TimeInterval) async throws -> Void
    package typealias NowFunction = @Sendable () -> Date

    private static let activeCopilotIntervalSeconds: TimeInterval = 15
    private static let foregroundDebounceSeconds: TimeInterval = 10
    private static let maxBackoffIntervalSeconds: TimeInterval = 900
    private static let maxBackoffExponent = 6
    /// Minimum gap between a volatile refresh and any earlier refresh, so a node that keeps failing can't spin.
    private static let minVolatileRefreshGapSeconds: TimeInterval = 30
    /// A volatile refresh only runs if it lands at least this long before the next full sync (which covers it).
    private static let volatileRefreshLeadSeconds: TimeInterval = 15

    private let preferencesStore: any PreferencesStore
    private let onBackgroundRefresh: @Sendable () async -> Void
    private let onSnoozeWake: @Sendable () async -> Void
    private let hasActiveCopilotSession: @Sendable () async -> Bool
    private let earliestSnoozeWakeDate: @Sendable () async -> Date?
    private let nextEligibleRefreshDate: @Sendable () async -> Date?
    private let consecutiveSyncFailures: @Sendable () async -> Int
    private let nextVolatileRefreshDate: @Sendable () async -> Date?
    private let onVolatileRefresh: @Sendable () async -> Void
    private let sleep: SleepFunction
    private let now: NowFunction

    private var isAuthenticated = false
    private var isAppActive = true
    private var isSystemAwake = true
    private var isOnline = true
    private var lastRefreshTriggeredAt: Date?
    private var lastVolatileRefreshAt: Date?
    /// Start of the current full-sync interval (loop start or last full sync). Once a volatile tick has run, the next
    /// full sync is timed from here rather than from that tick, so volatile ticks can't keep pushing it back.
    private var fullSyncAnchorAt: Date?
    private var volatileRanSinceFullSync = false
    private var loopTask: Task<Void, Never>?

    package init(
        preferencesStore: any PreferencesStore,
        onBackgroundRefresh: @escaping @Sendable () async -> Void,
        onSnoozeWake: @escaping @Sendable () async -> Void,
        hasActiveCopilotSession: @escaping @Sendable () async -> Bool = { false },
        earliestSnoozeWakeDate: @escaping @Sendable () async -> Date? = { nil },
        nextEligibleRefreshDate: @escaping @Sendable () async -> Date? = { nil },
        consecutiveSyncFailures: @escaping @Sendable () async -> Int = { 0 },
        nextVolatileRefreshDate: @escaping @Sendable () async -> Date? = { nil },
        onVolatileRefresh: @escaping @Sendable () async -> Void = {},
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
        self.nextVolatileRefreshDate = nextVolatileRefreshDate
        self.onVolatileRefresh = onVolatileRefresh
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
    package func nextTickPlan() async -> SyncTickPlan {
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
        let sinceFullSync = volatileRanSinceFullSync ? fullSyncAnchorAt.map { current.timeIntervalSince($0) } ?? 0 : 0
        let remainingInterval = max(backedOffInterval - sinceFullSync, 0)
        let eligibleDate = await nextEligibleRefreshDate()
        let pollInterval: TimeInterval
        if let eligibleDate {
            let untilEligible = max(eligibleDate.timeIntervalSince(current), 0)
            pollInterval = max(remainingInterval, untilEligible)
        } else {
            pollInterval = remainingInterval
        }

        var plan = SyncTickPlan(delaySeconds: pollInterval, action: .fullSync)
        // Volatile ticks only while healthy: backoff and rate-limit cooldowns hold every GraphQL request.
        let isCoolingDown = eligibleDate.map { $0 > current } ?? false
        if failures == 0, !isCoolingDown, let due = await nextVolatileRefreshDate() {
            let lastAnyRefresh = [lastRefreshTriggeredAt, lastVolatileRefreshAt].compactMap { $0 }.max()
            let gapRemaining = lastAnyRefresh.map {
                Self.minVolatileRefreshGapSeconds - current.timeIntervalSince($0)
            }
            let untilDue = max(due.timeIntervalSince(current), gapRemaining ?? 0, 0)
            if untilDue + Self.volatileRefreshLeadSeconds <= pollInterval {
                plan = SyncTickPlan(delaySeconds: untilDue, action: .volatileRefresh)
            }
        }

        if let earliestWake = await earliestSnoozeWakeDate() {
            let untilWake = max(earliestWake.timeIntervalSince(current), 0)
            if untilWake < plan.delaySeconds {
                return SyncTickPlan(delaySeconds: untilWake, action: .snoozeWake)
            }
        }
        return plan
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
        switch plan.action {
        case .snoozeWake:
            await onSnoozeWake()
        case .volatileRefresh:
            lastVolatileRefreshAt = now()
            volatileRanSinceFullSync = true
            await onVolatileRefresh()
        case .fullSync:
            lastRefreshTriggeredAt = now()
            fullSyncAnchorAt = lastRefreshTriggeredAt
            volatileRanSinceFullSync = false
            await onBackgroundRefresh()
        }
    }

    private var canPoll: Bool {
        isAuthenticated && isAppActive && isSystemAwake && isOnline
    }

    private func updateLoopState() {
        if canPoll {
            guard loopTask == nil else { return }
            fullSyncAnchorAt = now()
            volatileRanSinceFullSync = false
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
        fullSyncAnchorAt = current
        volatileRanSinceFullSync = false
        await onBackgroundRefresh()
    }
}
