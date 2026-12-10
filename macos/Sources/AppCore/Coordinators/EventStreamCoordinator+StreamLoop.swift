import Domain
import Foundation
import GitHubAPI
import Storage

// MARK: - Per-PR SSE supervision loop, idle watchdog, reconnect backoff & burst coalescing

extension EventStreamCoordinator {
    func runStreamSupervisionLoop(
        target: StreamTarget,
        generation: UInt64,
        client: any GitHubEventStreamProviding
    ) async {
        assertNotMainThread()
        var reconnectDelay = Self.minReconnectDelaySeconds
        var attempt = 0
        var consecutiveExpirations = 0
        var resubscribedThisCycle = false
        var needsCatchUpRefresh = false

        while !Task.isCancelled && isCurrentGeneration(generation, for: target.id) {
            // 1. Ensure an active subscription exists for this PR.
            let subscriptionID: String
            if let existing = validCachedSubscription(for: target.id) {
                subscriptionID = existing.id
                updateStreamMetadata(
                    for: target.id,
                    generation: generation,
                    subscriptionID: existing.id,
                    expiresAt: existing.expiresAt
                )
            } else {
                switch await ensureSubscription(
                    for: target,
                    generation: generation,
                    client: client
                ) {
                case .ready(let sub):
                    subscriptionID = sub.id
                case .stop:
                    return
                }
            }

            guard !Task.isCancelled && isCurrentGeneration(generation, for: target.id) else { return }

            // 2. Open SSE stream.
            let stream: AsyncThrowingStream<GitHubStreamMessage, any Error>
            do {
                stream = try await client.openEventStream(subscriptionID: subscriptionID)
            } catch is CancellationError {
                return
            } catch let streamError as GitHubEventStreamError {
                switch streamError {
                case .subscriptionNotFound:
                    cachedSubscriptions.removeValue(forKey: target.id)
                    if !resubscribedThisCycle {
                        resubscribedThisCycle = true
                        needsCatchUpRefresh = true
                        continue
                    }
                    await markStreamFailed(
                        for: target.id,
                        generation: generation,
                        message: "Subscription not found"
                    )
                    return

                case .previewNotEnabled:
                    await handlePreviewNotEnabledFromStream(callingGeneration: generation)
                    return

                case .unsupportedHost:
                    await handleUnsupportedHostFromStream(callingGeneration: generation)
                    return

                case .retryableServerError(_, let retryAfter, _):
                    attempt += 1
                    let wait = computeBackoff(baseDelay: reconnectDelay, retryAfter: retryAfter)
                    await markStreamReconnecting(
                        for: target.id,
                        generation: generation,
                        attempt: attempt,
                        nextRetryAt: now().addingTimeInterval(wait)
                    )
                    guard await sleepForBackoff(wait) else { return }
                    reconnectDelay = min(reconnectDelay * 2, Self.maxReconnectDelaySeconds)
                    needsCatchUpRefresh = true
                    continue

                case .unexpectedContentType, .subscriptionLimitReached, .invalidSubscriptionRequest:
                    await markStreamFailed(
                        for: target.id,
                        generation: generation,
                        message: streamError.localizedDescription
                    )
                    return
                }
            } catch let apiError as GitHubAPIError {
                switch apiError {
                case .unauthorized:
                    await handleUnauthorizedFromStream(callingGeneration: generation)
                    return

                case .network:
                    attempt += 1
                    let wait = computeBackoff(baseDelay: reconnectDelay, retryAfter: nil)
                    await markStreamReconnecting(
                        for: target.id,
                        generation: generation,
                        attempt: attempt,
                        nextRetryAt: now().addingTimeInterval(wait)
                    )
                    guard await sleepForBackoff(wait) else { return }
                    reconnectDelay = min(reconnectDelay * 2, Self.maxReconnectDelaySeconds)
                    needsCatchUpRefresh = true
                    continue

                case .rateLimited(_, let resetAt, _):
                    attempt += 1
                    let wait = computeBackoff(
                        baseDelay: reconnectDelay,
                        retryAfter: rateLimitRetryAfter(resetAt: resetAt)
                    )
                    await markStreamReconnecting(
                        for: target.id,
                        generation: generation,
                        attempt: attempt,
                        nextRetryAt: now().addingTimeInterval(wait)
                    )
                    guard await sleepForBackoff(wait) else { return }
                    reconnectDelay = min(reconnectDelay * 2, Self.maxReconnectDelaySeconds)
                    needsCatchUpRefresh = true
                    continue

                default:
                    await markStreamFailed(
                        for: target.id,
                        generation: generation,
                        message: apiError.localizedDescription
                    )
                    return
                }
            } catch {
                attempt += 1
                let wait = computeBackoff(baseDelay: reconnectDelay, retryAfter: nil)
                await markStreamReconnecting(
                    for: target.id,
                    generation: generation,
                    attempt: attempt,
                    nextRetryAt: now().addingTimeInterval(wait)
                )
                guard await sleepForBackoff(wait) else { return }
                reconnectDelay = min(reconnectDelay * 2, Self.maxReconnectDelaySeconds)
                needsCatchUpRefresh = true
                continue
            }

            // 3. Stream attached — mark connected and perform catch-up read if recovering from a gap.
            resubscribedThisCycle = false
            attempt = 0
            await markStreamConnected(for: target.id, generation: generation)
            if needsCatchUpRefresh {
                needsCatchUpRefresh = false
                scheduleDebouncedRefresh(for: target, generation: generation)
            }

            // 4. Consume SSE messages with a 45 s idle watchdog.
            let outcome = await consumeStreamWithIdleWatchdog(
                stream: stream,
                target: target,
                generation: generation
            )

            guard !Task.isCancelled && isCurrentGeneration(generation, for: target.id) else { return }

            if outcome.deliveredActivity {
                reconnectDelay = Self.minReconnectDelaySeconds
                consecutiveExpirations = 0
            }

            switch outcome.termination {
            case .streamEnd(let end):
                if end.outcome == "reconnect" {
                    attempt += 1
                    let wait = computeBackoff(baseDelay: reconnectDelay, retryAfter: nil)
                    await markStreamReconnecting(
                        for: target.id,
                        generation: generation,
                        attempt: attempt,
                        nextRetryAt: now().addingTimeInterval(wait)
                    )
                    guard await sleepForBackoff(wait) else { return }
                    reconnectDelay = min(reconnectDelay * 2, Self.maxReconnectDelaySeconds)
                    needsCatchUpRefresh = true
                    continue
                }
                if end.outcome == "subscription_ended" && end.reason == "expired" {
                    cachedSubscriptions.removeValue(forKey: target.id)
                    resubscribedThisCycle = true
                    needsCatchUpRefresh = true
                    consecutiveExpirations += 1
                    // First expiration after healthy activity resubscribes immediately;
                    // repeated consecutive expirations back off to avoid hammering GitHub.
                    if consecutiveExpirations > 1 {
                        attempt += 1
                        let wait = computeBackoff(baseDelay: reconnectDelay, retryAfter: nil)
                        await markStreamReconnecting(
                            for: target.id,
                            generation: generation,
                            attempt: attempt,
                            nextRetryAt: now().addingTimeInterval(wait)
                        )
                        guard await sleepForBackoff(wait) else { return }
                        reconnectDelay = min(reconnectDelay * 2, Self.maxReconnectDelaySeconds)
                    }
                    continue
                }
                // `deleted`, `access_revoked`, or unknown terminal outcome: stop cleanly without recreating.
                cachedSubscriptions.removeValue(forKey: target.id)
                if end.reason == "access_revoked" {
                    await markStreamFailed(
                        for: target.id,
                        generation: generation,
                        message: "Access to pull request was revoked"
                    )
                } else {
                    await removeStoppedStream(for: target.id, generation: generation)
                }
                return

            case .eof, .idleTimeout, .error:
                attempt += 1
                let wait = computeBackoff(baseDelay: reconnectDelay, retryAfter: nil)
                await markStreamReconnecting(
                    for: target.id,
                    generation: generation,
                    attempt: attempt,
                    nextRetryAt: now().addingTimeInterval(wait)
                )
                guard await sleepForBackoff(wait) else { return }
                reconnectDelay = min(reconnectDelay * 2, Self.maxReconnectDelaySeconds)
                needsCatchUpRefresh = true
                continue
            }
        }
    }

    // MARK: - Subscription Creation

    private enum EnsureSubscriptionOutcome {
        case ready(CachedSubscription)
        case stop
    }

    private func ensureSubscription(
        for target: StreamTarget,
        generation: UInt64,
        client: any GitHubEventStreamProviding
    ) async -> EnsureSubscriptionOutcome {
        var delay = Self.minReconnectDelaySeconds
        var attempt = 0

        while !Task.isCancelled && isCurrentGeneration(generation, for: target.id) {
            do {
                let created = try await client.createSubscription(
                    resourceURL: target.url,
                    eventTypes: GitHubEventType.allPullRequestEvents
                )
                let cached = CachedSubscription(
                    id: created.subscription.id,
                    expiresAt: created.subscription.expiresAt,
                    lastUsedAt: now(),
                    createdByUs: created.wasCreated
                )
                cachedSubscriptions[target.id] = cached
                evictLRUInactiveSubscriptions()
                updateStreamMetadata(
                    for: target.id,
                    generation: generation,
                    subscriptionID: cached.id,
                    expiresAt: cached.expiresAt
                )
                return .ready(cached)
            } catch is CancellationError {
                return .stop
            } catch let streamError as GitHubEventStreamError {
                switch streamError {
                case .previewNotEnabled:
                    await handlePreviewNotEnabledFromStream(callingGeneration: generation)
                    return .stop

                case .unsupportedHost:
                    await handleUnsupportedHostFromStream(callingGeneration: generation)
                    return .stop

                case .subscriptionLimitReached(let message):
                    limitReached = true
                    await onActivityEntry(
                        ActivityEntry(
                            timestamp: now(),
                            category: .api,
                            summary: "Event subscription limit reached; remaining PRs use polling",
                            endpointOrAction: "POST /event-subscriptions",
                            httpStatus: 422,
                            outcome: .warning,
                            redactedDetails: SecretRedactor.redact(message),
                            webURL: target.url
                        )
                    )
                    await removeStoppedStream(for: target.id, generation: generation)
                    return .stop

                case .retryableServerError(_, let retryAfter, _):
                    attempt += 1
                    let wait = computeBackoff(baseDelay: delay, retryAfter: retryAfter)
                    await markStreamReconnecting(
                        for: target.id,
                        generation: generation,
                        attempt: attempt,
                        nextRetryAt: now().addingTimeInterval(wait)
                    )
                    guard await sleepForBackoff(wait) else { return .stop }
                    delay = min(delay * 2, Self.maxReconnectDelaySeconds)

                case .subscriptionNotFound, .invalidSubscriptionRequest, .unexpectedContentType:
                    await markStreamFailed(
                        for: target.id,
                        generation: generation,
                        message: streamError.localizedDescription
                    )
                    return .stop
                }
            } catch let apiError as GitHubAPIError {
                switch apiError {
                case .unauthorized:
                    await handleUnauthorizedFromStream(callingGeneration: generation)
                    return .stop

                case .network:
                    attempt += 1
                    let wait = computeBackoff(baseDelay: delay, retryAfter: nil)
                    await markStreamReconnecting(
                        for: target.id,
                        generation: generation,
                        attempt: attempt,
                        nextRetryAt: now().addingTimeInterval(wait)
                    )
                    guard await sleepForBackoff(wait) else { return .stop }
                    delay = min(delay * 2, Self.maxReconnectDelaySeconds)
                    continue

                case .rateLimited(_, let resetAt, _):
                    attempt += 1
                    let wait = computeBackoff(
                        baseDelay: delay,
                        retryAfter: rateLimitRetryAfter(resetAt: resetAt)
                    )
                    await markStreamReconnecting(
                        for: target.id,
                        generation: generation,
                        attempt: attempt,
                        nextRetryAt: now().addingTimeInterval(wait)
                    )
                    guard await sleepForBackoff(wait) else { return .stop }
                    delay = min(delay * 2, Self.maxReconnectDelaySeconds)
                    continue

                default:
                    await markStreamFailed(
                        for: target.id,
                        generation: generation,
                        message: apiError.localizedDescription
                    )
                    return .stop
                }
            } catch {
                attempt += 1
                let wait = computeBackoff(baseDelay: delay, retryAfter: nil)
                await markStreamReconnecting(
                    for: target.id,
                    generation: generation,
                    attempt: attempt,
                    nextRetryAt: now().addingTimeInterval(wait)
                )
                guard await sleepForBackoff(wait) else { return .stop }
                delay = min(delay * 2, Self.maxReconnectDelaySeconds)
            }
        }
        return .stop
    }

    // MARK: - Stream Consumption & Idle Watchdog

    private enum StreamTermination {
        case streamEnd(GitHubStreamEnd)
        case eof
        case idleTimeout
        case error
    }

    private struct StreamConsumptionResult: Sendable {
        let deliveredActivity: Bool
        let termination: StreamTermination
    }

    private func consumeStreamWithIdleWatchdog(
        stream: AsyncThrowingStream<GitHubStreamMessage, any Error>,
        target: StreamTarget,
        generation: UInt64
    ) async -> StreamConsumptionResult {
        let watchdog = StreamIdleWatchdog(timeoutSeconds: idleTimeoutSeconds, sleep: sleep)
        let readerTask = Task.detached(priority: .utility) { [weak self] () -> StreamConsumptionResult in
            var delivered = false
            do {
                for try await message in stream {
                    guard !Task.isCancelled else {
                        return StreamConsumptionResult(deliveredActivity: delivered, termination: .eof)
                    }
                    await watchdog.reset()
                    switch message {
                    case .heartbeat:
                        // Heartbeats prove liveness and reset backoff, but must never emit UI snapshots.
                        delivered = true

                    case .event(let event):
                        delivered = true
                        await self?.handleIncomingEvent(event, target: target, generation: generation)

                    case .streamEnd(let end):
                        return StreamConsumptionResult(deliveredActivity: delivered, termination: .streamEnd(end))
                    }
                }
                return StreamConsumptionResult(deliveredActivity: delivered, termination: .eof)
            } catch is CancellationError {
                let wasIdle = await watchdog.hasTimedOut()
                return StreamConsumptionResult(
                    deliveredActivity: delivered,
                    termination: wasIdle ? .idleTimeout : .eof
                )
            } catch {
                return StreamConsumptionResult(deliveredActivity: delivered, termination: .error)
            }
        }

        await watchdog.start {
            readerTask.cancel()
        }

        let result = await withTaskCancellationHandler {
            await readerTask.value
        } onCancel: {
            readerTask.cancel()
        }

        await watchdog.stop()
        if await watchdog.hasTimedOut() {
            return StreamConsumptionResult(deliveredActivity: result.deliveredActivity, termination: .idleTimeout)
        }
        return result
    }

    private func handleIncomingEvent(
        _ event: GitHubCloudEvent,
        target: StreamTarget,
        generation: UInt64
    ) async {
        guard isCurrentGeneration(generation, for: target.id),
            var entry = activeStreams[target.id]
        else { return }

        let receivedAt = now()
        entry.state = ActiveEventStream(
            id: entry.state.id,
            repositoryFullName: entry.state.repositoryFullName,
            prNumber: entry.state.prNumber,
            title: entry.state.title,
            url: entry.state.url,
            subscriptionID: entry.state.subscriptionID,
            eventTypes: entry.state.eventTypes,
            connectionState: .connected,
            connectedAt: entry.state.connectedAt ?? receivedAt,
            expiresAt: entry.state.expiresAt,
            lastEventAt: receivedAt,
            lastEventType: event.type,
            isFocusedTask: entry.state.isFocusedTask
        )
        activeStreams[target.id] = entry

        let summary = Self.formatActivitySummary(event: event, target: target)
        await onActivityEntry(
            ActivityEntry(
                timestamp: receivedAt,
                category: .api,
                summary: summary,
                endpointOrAction: "SSE \(event.rawType)",
                outcome: .ok,
                webURL: target.url
            )
        )
        await publishStateIfChanged()
        pendingEventTypes[target.id, default: []].insert(event.type)
        scheduleDebouncedRefresh(for: target, generation: generation)
    }

    /// Coalesces bursts of events for the same PR (e.g. multiple check suites finishing together)
    /// into a single background single-PR GraphQL refetch.
    private func scheduleDebouncedRefresh(for target: StreamTarget, generation: UInt64) {
        debounceTasks[target.id]?.cancel()
        let debounceDelay = eventDebounceSeconds
        let sleepFn = sleep
        let refreshHandler = onPullRequestRefresh
        debounceTasks[target.id] = Task.detached(priority: .utility) { [weak self] in
            if debounceDelay > 0 {
                do {
                    try await sleepFn(debounceDelay)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }
            guard
                let eventTypes = await self?.takeDebouncedEventTypes(for: target.id, generation: generation)
            else { return }
            await refreshHandler(target.repoOwner, target.repoName, target.prNumber, target.id, eventTypes)
        }
    }

    /// The events coalesced for `id`, or nil when the refresh should be dropped (stream stopped or superseded).
    private func takeDebouncedEventTypes(for id: TaskCanonicalID, generation: UInt64) -> Set<GitHubEventType>? {
        guard canRunStreams, isCurrentGeneration(generation, for: id) else { return nil }
        debounceTasks.removeValue(forKey: id)
        return pendingEventTypes.removeValue(forKey: id) ?? []
    }

    // MARK: - State Helpers

    private func validCachedSubscription(for id: TaskCanonicalID) -> CachedSubscription? {
        guard let cached = cachedSubscriptions[id] else { return nil }
        // Treat subscriptions expiring within 60 seconds as expired so we proactively renew them.
        if cached.expiresAt.timeIntervalSince(now()) <= 60 {
            cachedSubscriptions.removeValue(forKey: id)
            return nil
        }
        return cached
    }

    private func isCurrentGeneration(_ generation: UInt64, for id: TaskCanonicalID) -> Bool {
        activeStreams[id]?.generation == generation
    }

    private func updateStreamMetadata(
        for id: TaskCanonicalID,
        generation: UInt64,
        subscriptionID: String,
        expiresAt: Date
    ) {
        guard isCurrentGeneration(generation, for: id), var entry = activeStreams[id] else { return }
        entry.state = ActiveEventStream(
            id: entry.state.id,
            repositoryFullName: entry.state.repositoryFullName,
            prNumber: entry.state.prNumber,
            title: entry.state.title,
            url: entry.state.url,
            subscriptionID: subscriptionID,
            eventTypes: entry.state.eventTypes,
            connectionState: entry.state.connectionState,
            connectedAt: entry.state.connectedAt,
            expiresAt: expiresAt,
            lastEventAt: entry.state.lastEventAt,
            lastEventType: entry.state.lastEventType,
            isFocusedTask: entry.state.isFocusedTask
        )
        activeStreams[id] = entry
    }

    private func markStreamConnected(for id: TaskCanonicalID, generation: UInt64) async {
        guard isCurrentGeneration(generation, for: id), var entry = activeStreams[id] else { return }
        entry.state = ActiveEventStream(
            id: entry.state.id,
            repositoryFullName: entry.state.repositoryFullName,
            prNumber: entry.state.prNumber,
            title: entry.state.title,
            url: entry.state.url,
            subscriptionID: entry.state.subscriptionID,
            eventTypes: entry.state.eventTypes,
            connectionState: .connected,
            connectedAt: now(),
            expiresAt: entry.state.expiresAt,
            lastEventAt: entry.state.lastEventAt,
            lastEventType: entry.state.lastEventType,
            isFocusedTask: entry.state.isFocusedTask
        )
        activeStreams[id] = entry
        await publishStateIfChanged()
    }

    private func markStreamReconnecting(
        for id: TaskCanonicalID,
        generation: UInt64,
        attempt: Int,
        nextRetryAt: Date?
    ) async {
        guard isCurrentGeneration(generation, for: id), var entry = activeStreams[id] else { return }
        entry.state = ActiveEventStream(
            id: entry.state.id,
            repositoryFullName: entry.state.repositoryFullName,
            prNumber: entry.state.prNumber,
            title: entry.state.title,
            url: entry.state.url,
            subscriptionID: entry.state.subscriptionID,
            eventTypes: entry.state.eventTypes,
            connectionState: .reconnecting(attempt: attempt, nextRetryAt: nextRetryAt),
            connectedAt: entry.state.connectedAt,
            expiresAt: entry.state.expiresAt,
            lastEventAt: entry.state.lastEventAt,
            lastEventType: entry.state.lastEventType,
            isFocusedTask: entry.state.isFocusedTask
        )
        activeStreams[id] = entry
        await publishStateIfChanged()
    }

    private func markStreamFailed(for id: TaskCanonicalID, generation: UInt64, message: String) async {
        guard isCurrentGeneration(generation, for: id), var entry = activeStreams[id] else { return }
        entry.state = ActiveEventStream(
            id: entry.state.id,
            repositoryFullName: entry.state.repositoryFullName,
            prNumber: entry.state.prNumber,
            title: entry.state.title,
            url: entry.state.url,
            subscriptionID: entry.state.subscriptionID,
            eventTypes: entry.state.eventTypes,
            connectionState: .failed(message: SecretRedactor.redact(message)),
            connectedAt: entry.state.connectedAt,
            expiresAt: entry.state.expiresAt,
            lastEventAt: entry.state.lastEventAt,
            lastEventType: entry.state.lastEventType,
            isFocusedTask: entry.state.isFocusedTask
        )
        activeStreams[id] = entry
        await publishStateIfChanged()
    }

    private func removeStoppedStream(for id: TaskCanonicalID, generation: UInt64) async {
        guard isCurrentGeneration(generation, for: id) else { return }
        activeStreams.removeValue(forKey: id)
        debounceTasks.removeValue(forKey: id)?.cancel()
        await publishStateIfChanged()
    }

    func handleUnauthorizedFromStream(callingGeneration: UInt64? = nil) async {
        isAuthenticated = false
        await cancelAllStreams(excludingGeneration: callingGeneration)
        await publishStateIfChanged()
        await onUnauthorized(.tokenExpiredOrRevoked)
    }

    private func handlePreviewNotEnabledFromStream(callingGeneration: UInt64) async {
        availability = .previewNotEnabled
        await cancelAllStreams(excludingGeneration: callingGeneration)
        await publishStateIfChanged()
    }

    private func handleUnsupportedHostFromStream(callingGeneration: UInt64) async {
        availability = .unsupportedHost
        await cancelAllStreams(excludingGeneration: callingGeneration)
        await publishStateIfChanged()
    }

    private func rateLimitRetryAfter(resetAt: Date?) -> TimeInterval? {
        guard let resetAt else { return nil }
        return max(resetAt.timeIntervalSince(now()), 0)
    }

    private func computeBackoff(baseDelay: TimeInterval, retryAfter: TimeInterval?) -> TimeInterval {
        let base = max(baseDelay, retryAfter ?? 0)
        let jitter = max(jitterFactor(), 0)
        return base * (1.0 + jitter)
    }

    private func sleepForBackoff(_ delay: TimeInterval) async -> Bool {
        guard delay > 0 else { return !Task.isCancelled }
        do {
            try await sleep(delay)
            return !Task.isCancelled
        } catch {
            return false
        }
    }

    private static func formatActivitySummary(event: GitHubCloudEvent, target: StreamTarget) -> String {
        let ref = "\(target.repositoryFullName)#\(target.prNumber)"
        switch event.type {
        case .pullRequestReviewSubmitted:
            return "Live event: review submitted on \(ref)"
        case .pullRequestStateChanged:
            return "Live event: PR state changed on \(ref)"
        case .pullRequestHeadChanged:
            return "Live event: new commits pushed on \(ref)"
        case .pullRequestMergeConflict:
            return "Live event: merge conflict detected on \(ref)"
        case .pullRequestCheckSuiteStatusChanged:
            if let conclusion = event.conclusion, !conclusion.isEmpty {
                return "Live event: check suite \(conclusion) on \(ref)"
            }
            return "Live event: check suite completed on \(ref)"
        case .unknown(let raw):
            return "Live event: \(raw) on \(ref)"
        }
    }
}

/// Resets an idle timer on each stream message and triggers `onTimeout` when no data or heartbeat arrives
/// within `timeoutSeconds`.
private actor StreamIdleWatchdog {
    private let timeoutSeconds: TimeInterval
    private let sleep: EventStreamCoordinator.SleepFunction
    private var onTimeout: (@Sendable () -> Void)?
    private var timerTask: Task<Void, Never>?
    private var timerGeneration: UInt64 = 0
    private var timedOut = false
    private var stopped = false

    init(timeoutSeconds: TimeInterval, sleep: @escaping EventStreamCoordinator.SleepFunction) {
        self.timeoutSeconds = timeoutSeconds
        self.sleep = sleep
    }

    func start(onTimeout: @escaping @Sendable () -> Void) {
        self.onTimeout = onTimeout
        arm()
    }

    func reset() {
        guard !stopped, !timedOut else { return }
        arm()
    }

    func stop() {
        stopped = true
        timerGeneration &+= 1
        timerTask?.cancel()
        timerTask = nil
    }

    func hasTimedOut() -> Bool { timedOut }

    private func arm() {
        timerTask?.cancel()
        timerGeneration &+= 1
        guard timeoutSeconds > 0, !stopped else { return }
        let expectedGeneration = timerGeneration
        let delay = timeoutSeconds
        let sleepFn = sleep
        timerTask = Task.detached(priority: .utility) { [weak self] in
            do {
                try await sleepFn(delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.fireTimeout(expectedGeneration: expectedGeneration)
        }
    }

    private func fireTimeout(expectedGeneration: UInt64) {
        guard !stopped, timerGeneration == expectedGeneration else { return }
        timedOut = true
        onTimeout?()
    }
}
