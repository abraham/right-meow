import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage
import TestSupport
import Testing

@Suite("EventStreamCoordinator & Live PR Refresh Tests")
struct EventStreamCoordinatorTests {
    private let scope = WorkspaceScope.personal(ownerLogin: "abraham")

    private func makeRankedPR(
        number: Int,
        title: String? = nil,
        isOpen: Bool = true,
        checks: SignalAvailability<ChecksRollup> = .known(.pending),
        reviewDecision: SignalAvailability<ReviewDecision> = .known(.reviewRequired),
        score: Double = 50
    ) -> RankedTask {
        let item = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#\(number)"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: number,
            title: title ?? "PR #\(number)",
            url: URL(string: "https://github.com/abraham/right-meow/pull/\(number)")!,
            authorLogin: "abraham",
            sources: [.authoredPR],
            isOpen: isOpen,
            updatedAt: Date(timeIntervalSince1970: 1_765_100_000),
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .known(.clean),
                checksState: checks,
                reviewDecision: reviewDecision,
                hasUnresolvedReviewThreads: .known(false)
            )
        )
        return RankedTask(
            item: item,
            deterministicScore: score,
            finalScore: score,
            reasons: []
        )
    }

    private func waitUntil(
        timeoutSeconds: TimeInterval = 2.0,
        _ condition: @Sendable () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
        while ContinuousClock.now < deadline {
            if await condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    @Test("Preview unavailable stays dormant with zero retries and records one informational Activity entry")
    func previewNotEnabledDormancy() async {
        let client = StubGitHubEventStreamClient(availabilityHandler: { .previewNotEnabled })
        let recorder = ActivityRecorder()
        let coordinator = EventStreamCoordinator(
            client: client,
            onPullRequestRefresh: { _, _, _, _, _ in },
            onActivityEntry: { entry in await recorder.append(entry) },
            sleep: { _ in }
        )

        await coordinator.setAuthenticated(true, userEnabled: true)
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 1)])
        )

        let probed = await waitUntil {
            await coordinator.currentState().availability == .previewNotEnabled
        }
        #expect(probed)
        #expect(await client.availabilityCallCount == 1)
        #expect(await client.createdResources.isEmpty)
        #expect(await coordinator.currentState().overallStatus == .unavailable(.previewNotEnabled))

        // Further target updates never re-probe or create subscriptions.
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 2)])
        )
        #expect(await client.availabilityCallCount == 1)
        #expect(await client.createdResources.isEmpty)

        let entries = await recorder.entries
        #expect(entries.count == 1)
        #expect(entries.first?.outcome == .ok)
    }

    @Test("Streams top 5 open PRs, never emits UI snapshots on heartbeats, and coalesces burst events into 1 refresh")
    func topFiveCapHeartbeatsAndBurstCoalescing() async {
        let channels = StreamChannelHub()
        let client = StubGitHubEventStreamClient(
            availabilityHandler: { .available },
            openStreamHandler: { subID in
                await channels.openStream(for: subID)
            }
        )
        let refreshes = RefreshRecorder()
        let stateEmissions = StateEmissionRecorder()

        let coordinator = EventStreamCoordinator(
            client: client,
            maxConcurrentStreams: 5,
            idleTimeoutSeconds: 60,
            eventDebounceSeconds: 0.05,
            onPullRequestRefresh: { owner, repo, number, id, _ in
                await refreshes.record(owner: owner, repo: repo, number: number, id: id)
            },
            sleep: { seconds in try await Task.sleep(for: .seconds(seconds)) },
            jitterFactor: { 0 },
            observer: { state in await stateEmissions.record(state) }
        )

        await coordinator.setAuthenticated(true, userEnabled: true)
        let sevenPRs = (1...7).map { makeRankedPR(number: $0, score: Double(100 - $0)) }
        await coordinator.updateTargets(from: FocusQueueState(scope: scope, rankedTasks: sevenPRs))

        let allFiveConnected = await waitUntil {
            await coordinator.currentState().overallStatus == .live(connectedCount: 5)
        }
        #expect(allFiveConnected)

        let state = await coordinator.currentState()
        #expect(state.streams.map(\.prNumber) == [1, 2, 3, 4, 5])
        #expect(state.streams.first?.isFocusedTask == true)
        #expect(state.streams.dropFirst().allSatisfy { !$0.isFocusedTask })

        // Heartbeats must never trigger observer / UI snapshot emissions.
        let countBeforeHeartbeats = await stateEmissions.count
        for _ in 0..<5 {
            await channels.yield(.heartbeat, to: "sub-1")
        }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(await stateEmissions.count == countBeforeHeartbeats)

        // Burst of 3 check suite events on PR #1 within debounce window coalesces into 1 refresh.
        for idx in 1...3 {
            await channels.yield(
                .event(
                    GitHubCloudEvent(
                        id: "evt-\(idx)",
                        type: .pullRequestCheckSuiteStatusChanged,
                        rawType: "com.github.pull_request.check_suite.status.changed.v1",
                        conclusion: idx == 3 ? "failure" : "success"
                    )
                ),
                to: "sub-1"
            )
        }

        let refreshed = await waitUntil {
            await refreshes.records.count == 1
        }
        #expect(refreshed)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(await refreshes.records.count == 1)
        #expect(await refreshes.records.first?.number == 1)

        await coordinator.shutdownAndCleanup()
    }

    @Test("LRU eviction and sign-out delete only Right Meow-created subscriptions after closing streams")
    func lruAndSignOutCleanup() async {
        let channels = StreamChannelHub()
        let clock = TestClock()
        let client = StubGitHubEventStreamClient(
            availabilityHandler: { .available },
            createHandler: { url, types in
                let num = url.lastPathComponent
                let now = clock.now()
                // PR #2 simulates a pre-existing external subscription (wasCreated == false) that we must NOT delete.
                return CreateSubscriptionResult(
                    subscription: GitHubEventSubscription(
                        id: "sub-\(num)",
                        resourceURL: url,
                        eventTypes: types,
                        createdAt: now,
                        expiresAt: now.addingTimeInterval(86_400)
                    ),
                    wasCreated: num != "2"
                )
            },
            openStreamHandler: { subID in
                await channels.openStream(for: subID)
            }
        )

        let coordinator = EventStreamCoordinator(
            client: client,
            maxConcurrentStreams: 2,
            maxCachedSubscriptions: 3,
            idleTimeoutSeconds: 60,
            onPullRequestRefresh: { _, _, _, _, _ in },
            sleep: { seconds in try await Task.sleep(for: .seconds(seconds)) },
            now: { clock.now() },
            jitterFactor: { 0 }
        )

        // Subscribe to PR #1 and then PR #2 at distinct clock times so PR #1 is strictly the least recently used.
        await coordinator.setAuthenticated(true, userEnabled: true)
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 1)])
        )
        #expect(await waitUntil { await coordinator.currentState().overallStatus == .live(connectedCount: 1) })

        clock.advance(by: 10)
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 2)])
        )
        #expect(await waitUntil { await coordinator.currentState().streams.map(\.prNumber) == [2] })
        #expect(await waitUntil { await coordinator.currentState().overallStatus == .live(connectedCount: 1) })
        #expect(await client.deletedSubscriptionIDs.isEmpty)

        // Rotate PR #1 out first so its lastUsedAt stays oldest, keeping PR #2 active at t+5.
        clock.advance(by: 5)
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 2), makeRankedPR(number: 3)])
        )
        #expect(await waitUntil { await coordinator.currentState().overallStatus == .live(connectedCount: 2) })

        // Rotate to PRs #3 and #4 -> cachedSubscriptions grows to 4 (exceeds cap 3), evicting oldest inactive PR #1.
        clock.advance(by: 10)
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 3), makeRankedPR(number: 4)])
        )
        #expect(await waitUntil { await client.deletedSubscriptionIDs.contains("sub-1") })
        #expect(await waitUntil { await coordinator.currentState().overallStatus == .live(connectedCount: 2) })

        // Sign out deletes our remaining owned subscriptions (#3, #4) but preserves external #2.
        await coordinator.resetForSignOutOrAccountSwitch()
        let deleted = Set(await client.deletedSubscriptionIDs)
        #expect(deleted == ["sub-1", "sub-3", "sub-4"])
        #expect(!deleted.contains("sub-2"))
    }

    @Test("Handles streamEnd reconnect, expired resubscribe, access_revoked stop, and idle watchdog reconnect")
    func streamEndAndIdleWatchdogBehavior() async {
        let script = StreamScriptActor()
        let clock = TestClock()
        let subCounter = CallCounter()
        let refreshes = RefreshRecorder()

        let client = StubGitHubEventStreamClient(
            availabilityHandler: { .available },
            createHandler: { url, types in
                await subCounter.increment()
                let idx = await subCounter.count
                let now = clock.now()
                return CreateSubscriptionResult(
                    subscription: GitHubEventSubscription(
                        id: "sub-gen-\(idx)",
                        resourceURL: url,
                        eventTypes: types,
                        createdAt: now,
                        expiresAt: now.addingTimeInterval(86_400)
                    ),
                    wasCreated: true
                )
            },
            openStreamHandler: { subID in
                await script.nextStream(for: subID)
            }
        )

        // Script for PR #1:
        // 1st open -> streamEnd(reconnect) -> reopens same sub-gen-1
        // 2nd open -> stalls -> idle watchdog fires -> reopens same sub-gen-1
        // 3rd open -> streamEnd(subscription_ended, expired) -> creates sub-gen-2 and opens it
        // 4th open -> streamEnd(subscription_ended, access_revoked) -> marks .failed and stops
        await script.enqueue([
            .immediate([.streamEnd(GitHubStreamEnd(outcome: "reconnect", reason: "max_age"))]),
            .stall,
            .immediate([.streamEnd(GitHubStreamEnd(outcome: "subscription_ended", reason: "expired"))]),
            .immediate([.streamEnd(GitHubStreamEnd(outcome: "subscription_ended", reason: "access_revoked"))]),
        ])

        let coordinator = EventStreamCoordinator(
            client: client,
            maxConcurrentStreams: 1,
            idleTimeoutSeconds: 0.03,
            eventDebounceSeconds: 0.01,
            onPullRequestRefresh: { owner, repo, number, id, _ in
                await refreshes.record(owner: owner, repo: repo, number: number, id: id)
            },
            sleep: { seconds in
                // Run watchdog delays briefly; compress reconnect backoff for fast deterministic test.
                let capped = min(seconds, 0.03)
                try await Task.sleep(for: .seconds(capped))
            },
            now: { clock.now() },
            jitterFactor: { 0 }
        )

        await coordinator.setAuthenticated(true, userEnabled: true)
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 1)])
        )

        let reachedFailed = await waitUntil(timeoutSeconds: 3.0) {
            if case .failed = await coordinator.currentState().streams.first?.connectionState {
                return true
            }
            return false
        }
        #expect(reachedFailed)
        #expect(await client.openedSubscriptionIDs == ["sub-gen-1", "sub-gen-1", "sub-gen-1", "sub-gen-2"])
        #expect(await subCounter.count == 2)
        // Catch-up refreshes fired after reconnects / resubscribe.
        #expect(await refreshes.records.count >= 1)
    }

    @Test("401 triggers auth recovery, 422 marks limitReached, and lifecycle pauses/resumes streams cleanly")
    func unauthorizedLimitAndLifecycle() async {
        let channels = StreamChannelHub()
        let unauthorizedCount = CallCounter()
        let client = StubGitHubEventStreamClient(
            availabilityHandler: { .available },
            openStreamHandler: { subID in
                await channels.openStream(for: subID)
            }
        )

        let coordinator = EventStreamCoordinator(
            client: client,
            maxConcurrentStreams: 2,
            idleTimeoutSeconds: 60,
            onPullRequestRefresh: { _, _, _, _, _ in },
            onUnauthorized: { _ in await unauthorizedCount.increment() },
            sleep: { seconds in try await Task.sleep(for: .seconds(seconds)) },
            jitterFactor: { 0 }
        )

        await coordinator.setAuthenticated(true, userEnabled: true)
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 1)])
        )
        #expect(await waitUntil { await coordinator.currentState().overallStatus == .live(connectedCount: 1) })

        // Resign active pauses streaming cleanly.
        await coordinator.handleLifecycle(.didResignActive)
        #expect(await coordinator.currentState().overallStatus == .paused(.inactive))
        #expect(await coordinator.currentState().streams.isEmpty)

        // Become active reconnects.
        await coordinator.handleLifecycle(.didBecomeActive)
        #expect(await waitUntil { await coordinator.currentState().overallStatus == .live(connectedCount: 1) })

        // Offline pauses, online resumes.
        await coordinator.handleLifecycle(.networkChanged(isOnline: false))
        #expect(await coordinator.currentState().overallStatus == .paused(.offline))
        await coordinator.handleLifecycle(.networkChanged(isOnline: true))
        #expect(await waitUntil { await coordinator.currentState().overallStatus == .live(connectedCount: 1) })

        // 422 limit on a new PR marks limitReached without spinning.
        await client.setCreateHandler { _, _ in
            throw GitHubEventStreamError.subscriptionLimitReached(message: "Subscription limit exceeded")
        }
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 1), makeRankedPR(number: 99)])
        )
        #expect(await waitUntil { await coordinator.currentState().limitReached })
        #expect(await coordinator.currentState().overallStatus == .degraded(connectedCount: 1, totalCount: 1))

        // 401 stops streams and calls onUnauthorized.
        await client.setCreateHandler { _, _ in
            throw GitHubAPIError.unauthorized(message: "Bad credentials")
        }
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 100)])
        )
        #expect(await waitUntil { await unauthorizedCount.count == 1 })
        #expect(await coordinator.currentState().overallStatus == .paused(.unauthenticated))
    }

    @Test("WorkspaceCoordinator.refreshPullRequest updates cached PR health while respecting focus pin")
    func workspaceRefreshPullRequestHonorsFocusPin() async throws {
        let now = Date(timeIntervalSince1970: 1_765_100_000)
        let cache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.stream.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        let pr1 = makeRankedPR(number: 1, checks: .known(.pending)).item
        let pr2 = makeRankedPR(number: 2, checks: .known(.passing)).item
        let pr2NowFailing = TaskItem(
            canonicalID: pr2.canonicalID,
            repoOwner: pr2.repoOwner,
            repoName: pr2.repoName,
            kind: .pullRequest,
            number: 2,
            title: "PR #2 failing CI",
            url: pr2.url,
            authorLogin: pr2.authorLogin,
            sources: [],
            isOpen: true,
            updatedAt: now.addingTimeInterval(60),
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .known(.conflicting),
                checksState: .known(.failing(count: 2)),
                reviewDecision: .known(.changesRequested),
                hasUnresolvedReviewThreads: .known(true)
            )
        )

        let pinState = FocusPinBox(pinned: true)
        let syncClient = StubGitHubSyncClient(
            workHandler: { _, _ in WorkspaceWorkBatch(authoredPRs: [pr1, pr2]) },
            singlePullRequestHandler: { _, _, number, _ in
                number == 2 ? pr2NowFailing : nil
            }
        )
        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cache,
            validatorStore: cache,
            userStateStore: userDB,
            preferencesStore: prefs,
            isFocusPinned: { await pinState.isPinned },
            now: { now }
        )

        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()

        // While pinned on PR #1, a new-commit event on PR #2 re-hydrates its content and volatile tiers (one node,
        // no full single-PR refetch) without yanking focus.
        await syncClient.setRemoteItem(pr2NowFailing)
        await syncClient.resetHydrationRequests()
        await coordinator.refreshPullRequest(
            owner: "abraham", repo: "right-meow", number: 2, canonicalID: pr2.canonicalID,
            eventTypes: [.pullRequestHeadChanged, .pullRequestCheckSuiteStatusChanged]
        )
        #expect(await syncClient.singlePullRequestCallCount == 0)
        #expect(await syncClient.hydrationRequests.map(\.canonicalID) == [pr2.canonicalID])
        #expect(await syncClient.hydrationRequests.first?.tiers == [.content, .volatile])
        if case .success(let queue, _) = await coordinator.currentState().loadState {
            #expect(queue.focusedTask?.id == pr1.canonicalID)
            let updatedPR2 = try #require(queue.rankedTasks.first { $0.id == pr2.canonicalID })
            #expect(updatedPR2.item.title == "PR #2 failing CI")
            #expect(updatedPR2.item.prHealth?.checksState == .known(.failing(count: 2)))
            #expect(updatedPR2.item.sources == [.authoredPR])
        } else {
            Issue.record("Expected .success queue after refreshPullRequest")
        }

        // Once unpinned, a check-suite event (volatile tier only) promotes critical PR #2 to #1.
        await pinState.setPinned(false)
        await syncClient.resetHydrationRequests()
        await coordinator.refreshPullRequest(
            owner: "abraham", repo: "right-meow", number: 2, canonicalID: pr2.canonicalID,
            eventTypes: [.pullRequestCheckSuiteStatusChanged]
        )
        #expect(await syncClient.hydrationRequests.first?.tiers == [.volatile])
        if case .success(let queue, _) = await coordinator.currentState().loadState {
            #expect(queue.focusedTask?.id == pr2.canonicalID)
        } else {
            Issue.record("Expected .success queue after unpinned refreshPullRequest")
        }

        // A PR the latest discovery didn't find (e.g. notification-only) has no node ID: full single-PR refetch.
        await coordinator.refreshPullRequest(
            owner: "abraham", repo: "right-meow", number: 3,
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#3"),
            eventTypes: [.pullRequestCheckSuiteStatusChanged]
        )
        #expect(await syncClient.singlePullRequestCallCount == 1)
    }

    @Test("Sleep pauses streams, background wake does not resume, and active wake recycles surviving sockets")
    func sleepAndBackgroundWakeLifecycle() async {
        let channels = StreamChannelHub()
        let client = StubGitHubEventStreamClient(
            availabilityHandler: { .available },
            openStreamHandler: { subID in
                await channels.openStream(for: subID)
            }
        )
        let coordinator = EventStreamCoordinator(
            client: client,
            idleTimeoutSeconds: 60,
            onPullRequestRefresh: { _, _, _, _, _ in },
            sleep: { seconds in try await Task.sleep(for: .seconds(seconds)) },
            jitterFactor: { 0 }
        )

        await coordinator.setAuthenticated(true, userEnabled: true)
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 1)])
        )
        #expect(await waitUntil { await coordinator.currentState().overallStatus == .live(connectedCount: 1) })
        #expect(await client.openedSubscriptionIDs == ["sub-1"])

        // System/display/lock sleep pauses streams cleanly.
        await coordinator.handleLifecycle(.willSleep)
        #expect(await coordinator.currentState().overallStatus == .paused(.inactive))
        #expect(await coordinator.currentState().streams.isEmpty)

        // If the app is in the background when the Mac wakes, streams must stay paused.
        await coordinator.handleLifecycle(.didResignActive)
        await coordinator.handleLifecycle(.didWakeFromSleep)
        #expect(await coordinator.currentState().overallStatus == .paused(.inactive))
        #expect(await client.openedSubscriptionIDs == ["sub-1"])

        // Returning to foreground resumes streaming.
        await coordinator.handleLifecycle(.didBecomeActive)
        #expect(await waitUntil { await coordinator.currentState().overallStatus == .live(connectedCount: 1) })
        #expect(await client.openedSubscriptionIDs == ["sub-1", "sub-1"])

        // Wake without a prior `.willSleep` must still recycle pre-sleep sockets so half-open TCP isn't kept.
        await coordinator.handleLifecycle(.didWakeFromSleep)
        #expect(await waitUntil { await client.openedSubscriptionIDs.count == 3 })
        #expect(await waitUntil { await coordinator.currentState().overallStatus == .live(connectedCount: 1) })

        await coordinator.shutdownAndCleanup()
    }

    @Test("Sign-out and account switch delete owned subscriptions before removing or replacing the OAuth token")
    func signOutAndAccountSwitchDeleteSubscriptionsBeforeTokenChanges() async throws {
        let now = Date(timeIntervalSince1970: 1_765_100_000)
        let cache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let suite = "com.abraham.right-meow.stream-auth.\(UUID().uuidString)"
        let prefs = UserDefaultsPreferencesStore(suiteName: suite)
        await prefs.resetToDefaults()

        let tokenStore = InMemoryTokenStore(
            initialSession: AuthSession(
                accessToken: "alice-token-1",
                user: AuthenticatedUser(login: "alice"),
                scopes: ["repo"],
                createdAt: now
            )
        )
        let pr1 = TaskItem(
            canonicalID: TaskCanonicalID("pr:alice/right-meow#1"),
            repoOwner: "alice",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 1,
            title: "Alice PR #1",
            url: URL(string: "https://github.com/alice/right-meow/pull/1")!,
            authorLogin: "alice",
            sources: [.authoredPR],
            isOpen: true,
            updatedAt: now
        )
        let syncClient = StubGitHubSyncClient(
            workHandler: { _, _ in WorkspaceWorkBatch(authoredPRs: [pr1]) }
        )
        let authClient = SwitchingTestAuthClient(
            nextToken: "bob-token",
            nextUser: AuthenticatedUser(login: "bob")
        )
        let deleteTokens = TokenCaptureRecorder()
        let channels = StreamChannelHub()
        let streamClient = StubGitHubEventStreamClient(
            availabilityHandler: { .available },
            deleteHandler: { subID in
                let token = try? await tokenStore.loadSession()?.accessToken
                await deleteTokens.record(subscriptionID: subID, token: token)
            },
            openStreamHandler: { subID in
                await channels.openStream(for: subID)
            }
        )
        let fallbackGitHub = GitHubClient(transport: FakeHTTPTransport(), clientID: "test")

        let container = AppContainer(
            configuration: AppConfiguration(oauthClientID: "test", enableBackgroundPolling: true),
            authClient: authClient,
            syncClient: syncClient,
            actionClient: fallbackGitHub,
            eventStreamClient: streamClient,
            cacheStore: cache,
            validatorStore: cache,
            blobStore: InMemoryArtifactBlobStore(),
            userStateStore: userDB,
            preferencesStore: prefs,
            activityLogStore: userDB,
            tokenStore: tokenStore,
            urlOpener: RecordingSystemIO(),
            clipboardCopier: RecordingSystemIO(),
            sleep: { seconds in
                // Fast-forward 1s device-flow polling while keeping 45s watchdog and 60s sync scheduler idle.
                if seconds <= 1 {
                    try await Task.sleep(for: .milliseconds(10))
                } else {
                    try await Task.sleep(for: .seconds(seconds))
                }
            },
            now: { now }
        )

        await container.start()
        await container.waitForWorkspaceSync()
        let connectedFirst = await waitUntil {
            let status = await container.snapshot().eventStreams.overallStatus
            return status == .live(connectedCount: 1)
        }
        #expect(connectedFirst)

        // 1. Explicit sign-out must delete owned subscription while alice's token is still in TokenStore.
        await container.handle(.signOut)
        let afterSignOutDeletes = await deleteTokens.records
        #expect(afterSignOutDeletes == [.init(subscriptionID: "sub-1", token: "alice-token-1")])
        #expect(try await tokenStore.loadSession() == nil)

        // 2. Sign back in as alice, open stream again, then switch directly to bob via Device Flow.
        try await tokenStore.saveSession(
            AuthSession(
                accessToken: "alice-token-2",
                user: AuthenticatedUser(login: "alice"),
                scopes: ["repo"],
                createdAt: now
            )
        )
        await container.start()
        await container.waitForWorkspaceSync()
        let connectedSecond = await waitUntil {
            let status = await container.snapshot().eventStreams.overallStatus
            return status == .live(connectedCount: 1)
        }
        #expect(connectedSecond)

        await container.handle(.startDeviceSignIn)
        await container.waitForAuthPolling()

        let allDeletes = await deleteTokens.records
        #expect(
            allDeletes == [
                .init(subscriptionID: "sub-1", token: "alice-token-1"),
                .init(subscriptionID: "sub-1", token: "alice-token-2"),
            ]
        )
        #expect(try await tokenStore.loadSession()?.accessToken == "bob-token")

        await container.shutdown()
        await prefs.resetToDefaults()
    }

    @Test("reconcileActiveStreams re-checks pause state after awaiting evicted stream cancellation")
    func reconcileReentrancyDoesNotStartStreamsWhilePaused() async {
        let createEntered = SignalFlag()
        let releaseCreate = SignalFlag()
        let channels = StreamChannelHub()

        let client = StubGitHubEventStreamClient(
            availabilityHandler: { .available },
            createHandler: { url, types in
                if url.lastPathComponent == "1" {
                    await createEntered.signal()
                    await releaseCreate.wait()
                }
                let now = Date()
                return CreateSubscriptionResult(
                    subscription: GitHubEventSubscription(
                        id: "sub-\(url.lastPathComponent)",
                        resourceURL: url,
                        eventTypes: types,
                        createdAt: now,
                        expiresAt: now.addingTimeInterval(86_400)
                    ),
                    wasCreated: true
                )
            },
            openStreamHandler: { subID in
                await channels.openStream(for: subID)
            }
        )

        let coordinator = EventStreamCoordinator(
            client: client,
            idleTimeoutSeconds: 60,
            onPullRequestRefresh: { _, _, _, _, _ in },
            sleep: { seconds in try await Task.sleep(for: .seconds(seconds)) },
            jitterFactor: { 0 }
        )

        await coordinator.setAuthenticated(true, userEnabled: true)
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 1)])
        )
        await createEntered.wait()

        // Evict PR #1 in favor of PR #2 — reconcileActiveStreams suspends awaiting PR #1's task exit.
        let reconcileTask = Task.detached {
            await coordinator.updateTargets(
                from: FocusQueueState(scope: scope, rankedTasks: [self.makeRankedPR(number: 2)])
            )
        }
        try? await Task.sleep(for: .milliseconds(25))

        // Pause while reconcileActiveStreams is suspended on PR #1's eviction.
        let pauseTask = Task.detached {
            await coordinator.handleLifecycle(.didResignActive)
        }
        #expect(await waitUntil { await coordinator.currentState().overallStatus == .paused(.inactive) })

        // Let PR #1 finish unwinding; PR #2 must NOT be started while paused.
        await releaseCreate.signal()
        await reconcileTask.value
        await pauseTask.value

        let state = await coordinator.currentState()
        #expect(state.overallStatus == .paused(.inactive))
        #expect(state.streams.isEmpty)
        #expect(await client.createdResources.map(\.lastPathComponent) == ["1"])
        #expect(await client.openedSubscriptionIDs.isEmpty)
    }

    @Test("Rate-limited create and stream-open responses back off until resetAt and recover")
    func rateLimitedBacksOffUntilResetAtAndRecovers() async {
        let clock = TestClock(Date(timeIntervalSince1970: 1_765_100_000))
        let createAttempts = CallCounter()
        let openAttempts = CallCounter()
        let sleepRecorder = SleepDelayRecorder()
        let channels = StreamChannelHub()

        let client = StubGitHubEventStreamClient(
            availabilityHandler: { .available },
            createHandler: { url, types in
                await createAttempts.increment()
                if await createAttempts.count == 1 {
                    throw GitHubAPIError.rateLimited(
                        resource: "core",
                        resetAt: clock.now().addingTimeInterval(12),
                        isSecondary: true
                    )
                }
                let now = clock.now()
                return CreateSubscriptionResult(
                    subscription: GitHubEventSubscription(
                        id: "sub-\(url.lastPathComponent)",
                        resourceURL: url,
                        eventTypes: types,
                        createdAt: now,
                        expiresAt: now.addingTimeInterval(86_400)
                    ),
                    wasCreated: true
                )
            },
            openStreamHandler: { subID in
                await openAttempts.increment()
                if await openAttempts.count == 1 {
                    throw GitHubAPIError.rateLimited(
                        resource: "core",
                        resetAt: clock.now().addingTimeInterval(20),
                        isSecondary: false
                    )
                }
                return await channels.openStream(for: subID)
            }
        )

        let coordinator = EventStreamCoordinator(
            client: client,
            idleTimeoutSeconds: 60,
            eventDebounceSeconds: 0,
            onPullRequestRefresh: { _, _, _, _, _ in },
            sleep: { seconds in
                if seconds < 50 {
                    await sleepRecorder.record(seconds)
                    try await Task.sleep(for: .milliseconds(5))
                } else {
                    try await Task.sleep(for: .seconds(seconds))
                }
            },
            now: { clock.now() },
            jitterFactor: { 0 }
        )

        await coordinator.setAuthenticated(true, userEnabled: true)
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 1)])
        )

        #expect(await waitUntil { await coordinator.currentState().overallStatus == .live(connectedCount: 1) })
        let recordedSleeps = await sleepRecorder.delays
        #expect(recordedSleeps == [12, 20])
        #expect(await createAttempts.count == 2)
        #expect(await openAttempts.count == 2)

        await coordinator.shutdownAndCleanup()
    }

    @Test("Consecutive expired stream ends without activity back off exponentially instead of tight-looping")
    func consecutiveExpiredStreamEndsBackOffExponentially() async {
        let script = StreamScriptActor()
        let clock = TestClock()
        let subCounter = CallCounter()
        let sleepRecorder = SleepDelayRecorder()

        let client = StubGitHubEventStreamClient(
            availabilityHandler: { .available },
            createHandler: { url, types in
                await subCounter.increment()
                let idx = await subCounter.count
                let now = clock.now()
                return CreateSubscriptionResult(
                    subscription: GitHubEventSubscription(
                        id: "sub-exp-\(idx)",
                        resourceURL: url,
                        eventTypes: types,
                        createdAt: now,
                        expiresAt: now.addingTimeInterval(86_400)
                    ),
                    wasCreated: true
                )
            },
            openStreamHandler: { subID in
                await script.nextStream(for: subID)
            }
        )

        // 4 immediate expired ends (0 activity), then healthy open:
        // 1st expires immediately (0 backoff), 2nd/3rd/4th back off 1s, 2s, 4s.
        let expiredEnd = GitHubStreamEnd(outcome: "subscription_ended", reason: "expired")
        await script.enqueue([
            .immediate([.streamEnd(expiredEnd)]),
            .immediate([.streamEnd(expiredEnd)]),
            .immediate([.streamEnd(expiredEnd)]),
            .immediate([.streamEnd(expiredEnd)]),
            .stall,
        ])

        let coordinator = EventStreamCoordinator(
            client: client,
            idleTimeoutSeconds: 60,
            eventDebounceSeconds: 0.5,
            onPullRequestRefresh: { _, _, _, _, _ in },
            sleep: { seconds in
                // Record reconnect backoff delays (>= 1s, < 50s); compress them for fast test execution.
                if seconds >= 1 && seconds < 50 {
                    await sleepRecorder.record(seconds)
                    try await Task.sleep(for: .milliseconds(5))
                } else {
                    try await Task.sleep(for: .seconds(seconds))
                }
            },
            now: { clock.now() },
            jitterFactor: { 0 }
        )

        await coordinator.setAuthenticated(true, userEnabled: true)
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 1)])
        )

        #expect(await waitUntil { await subCounter.count == 5 })
        #expect(await waitUntil { await coordinator.currentState().overallStatus == .live(connectedCount: 1) })
        #expect(await sleepRecorder.delays == [1, 2, 4])

        await coordinator.shutdownAndCleanup()
    }

    @Test("Heartbeats reset the idle watchdog across multiple timeout windows without reconnecting")
    func heartbeatsResetWatchdogAcrossMultipleIntervals() async {
        let channels = StreamChannelHub()
        let watchdogSleep = WatchdogSleepController()
        let client = StubGitHubEventStreamClient(
            availabilityHandler: { .available },
            openStreamHandler: { subID in
                await channels.openStream(for: subID)
            }
        )

        let coordinator = EventStreamCoordinator(
            client: client,
            idleTimeoutSeconds: 45,
            onPullRequestRefresh: { _, _, _, _, _ in },
            sleep: { seconds in try await watchdogSleep.sleep(seconds: seconds) },
            jitterFactor: { 0 }
        )

        await coordinator.setAuthenticated(true, userEnabled: true)
        await coordinator.updateTargets(
            from: FocusQueueState(scope: scope, rankedTasks: [makeRankedPR(number: 1)])
        )
        #expect(await waitUntil { await coordinator.currentState().overallStatus == .live(connectedCount: 1) })
        await watchdogSleep.waitForCallCount(1)

        // Each heartbeat must cancel the armed watchdog sleep and re-arm a new generation without reconnecting.
        for cycle in 2...5 {
            await channels.yield(.heartbeat, to: "sub-1")
            await watchdogSleep.waitForCallCount(cycle)
        }

        #expect(await waitUntil { await watchdogSleep.cancelledCount == 4 })
        #expect(await watchdogSleep.totalCalls == 5)
        #expect(await coordinator.currentState().overallStatus == .live(connectedCount: 1))
        #expect(await client.openedSubscriptionIDs == ["sub-1"])

        await coordinator.shutdownAndCleanup()
    }

    @Test("Routine Event Streams transitions avoid redundant Activity Log and Snooze store reads")
    func routineStreamTransitionsSkipRedundantStoreReads() async throws {
        let now = Date(timeIntervalSince1970: 1_765_100_000)
        let cache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let suite = "com.abraham.right-meow.stream-reads.\(UUID().uuidString)"
        let prefs = UserDefaultsPreferencesStore(suiteName: suite)
        await prefs.resetToDefaults()

        let countingUserStore = CountingUserStateStore()
        let countingActivityStore = CountingActivityLogStore()
        let tokenStore = InMemoryTokenStore(
            initialSession: AuthSession(
                accessToken: "token",
                user: AuthenticatedUser(login: "abraham"),
                scopes: ["repo"],
                createdAt: now
            )
        )
        let pr1 = makeRankedPR(number: 1).item
        let enrichment = EnrichmentPublished()
        let syncClient = StubGitHubSyncClient(workHandler: { _, _ in WorkspaceWorkBatch(authoredPRs: [pr1]) })
        let channels = StreamChannelHub()
        let streamClient = StubGitHubEventStreamClient(
            availabilityHandler: { .available },
            openStreamHandler: { subID in await channels.openStream(for: subID) }
        )
        let fallbackGitHub = GitHubClient(transport: FakeHTTPTransport(), clientID: "test")

        let container = AppContainer(
            configuration: AppConfiguration(oauthClientID: "test", enableBackgroundPolling: true),
            authClient: fallbackGitHub,
            syncClient: syncClient,
            actionClient: fallbackGitHub,
            eventStreamClient: streamClient,
            cacheStore: cache,
            validatorStore: cache,
            blobStore: InMemoryArtifactBlobStore(),
            userStateStore: countingUserStore,
            preferencesStore: prefs,
            activityLogStore: countingActivityStore,
            tokenStore: tokenStore,
            urlOpener: RecordingSystemIO(),
            clipboardCopier: RecordingSystemIO(),
            now: { now },
            onStateChange: { snapshot in
                if snapshot.workspace.focusedDetail != nil {
                    await enrichment.markPublished()
                }
            }
        )

        await container.start()
        await container.waitForWorkspaceSync()
        let connected = await waitUntil {
            let status = await container.snapshot().eventStreams.overallStatus
            return status == .live(connectedCount: 1)
        }
        #expect(connected)
        // Focused-card enrichment publishes its own workspace update (which re-reads both stores) on its own task.
        // Wait until that publish has fully landed, so only the stream transitions below are counted.
        #expect(await waitUntil { await enrichment.isPublished })

        // Reset counters after initial startup, then cycle stream pause/resume via offline/online.
        await countingActivityStore.resetReadCount()
        await countingUserStore.resetSnoozeReadCount()

        await container.handleLifecycle(.networkChanged(isOnline: false))
        #expect(await container.snapshot().eventStreams.overallStatus == .paused(.offline))

        #expect(await countingActivityStore.recentEntriesReadCount == 0)
        #expect(await countingUserStore.allActiveSnoozesReadCount == 0)

        await container.shutdown()
        await prefs.resetToDefaults()
    }
}

// MARK: - Test Helpers

private actor ActivityRecorder {
    private(set) var entries: [ActivityEntry] = []
    func append(_ entry: ActivityEntry) { entries.append(entry) }
}

private actor RefreshRecorder {
    struct Record: Equatable, Sendable {
        let owner: String
        let repo: String
        let number: Int
        let id: TaskCanonicalID
    }
    private(set) var records: [Record] = []
    func record(owner: String, repo: String, number: Int, id: TaskCanonicalID) {
        records.append(Record(owner: owner, repo: repo, number: number, id: id))
    }
}

private actor StateEmissionRecorder {
    private(set) var count = 0
    private(set) var last: EventStreamsCoreState?
    func record(_ state: EventStreamsCoreState) {
        count += 1
        last = state
    }
}

private actor StreamChannelHub {
    private var continuations: [String: AsyncThrowingStream<GitHubStreamMessage, any Error>.Continuation] = [:]

    func openStream(for subscriptionID: String) -> AsyncThrowingStream<GitHubStreamMessage, any Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: GitHubStreamMessage.self)
        continuations[subscriptionID] = continuation
        continuation.onTermination = { _ in
            Task { await self.remove(subscriptionID: subscriptionID) }
        }
        return stream
    }

    func yield(_ message: GitHubStreamMessage, to subscriptionID: String) {
        continuations[subscriptionID]?.yield(message)
    }

    private func remove(subscriptionID: String) {
        continuations.removeValue(forKey: subscriptionID)
    }
}

private actor StreamScriptActor {
    enum Step: Sendable {
        case immediate([GitHubStreamMessage])
        case stall
    }

    private var steps: [Step] = []

    func enqueue(_ newSteps: [Step]) {
        steps.append(contentsOf: newSteps)
    }

    func nextStream(for _: String) -> AsyncThrowingStream<GitHubStreamMessage, any Error> {
        let step = steps.isEmpty ? .stall : steps.removeFirst()
        switch step {
        case .immediate(let messages):
            return AsyncThrowingStream { continuation in
                for msg in messages {
                    continuation.yield(msg)
                }
                continuation.finish()
            }
        case .stall:
            return AsyncThrowingStream { _ in }
        }
    }
}

private actor FocusPinBox {
    var isPinned: Bool
    init(pinned: Bool) { self.isPinned = pinned }
    func setPinned(_ pinned: Bool) { self.isPinned = pinned }
}

private actor TokenCaptureRecorder {
    struct Record: Equatable, Sendable {
        let subscriptionID: String
        let token: String?
    }
    private(set) var records: [Record] = []
    func record(subscriptionID: String, token: String?) {
        records.append(Record(subscriptionID: subscriptionID, token: token))
    }
}

private actor SleepDelayRecorder {
    private(set) var delays: [TimeInterval] = []
    func record(_ seconds: TimeInterval) { delays.append(seconds) }
}

private actor SignalFlag {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        signaled = true
        for waiter in waiters {
            waiter.resume()
        }
        waiters.removeAll()
    }

    func wait() async {
        guard !signaled else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

private actor WatchdogSleepController {
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<Void, any Error>] = [:]
    private var cancelledBeforeRegister: Set<Int> = []
    private var countWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private(set) var totalCalls = 0
    private(set) var cancelledCount = 0

    nonisolated func sleep(seconds _: TimeInterval) async throws {
        let id = await beginSleep()
        try await withTaskCancellationHandler {
            try await waitForResume(id: id)
        } onCancel: {
            Task { await self.cancel(id: id) }
        }
    }

    func waitForCallCount(_ target: Int) async {
        guard totalCalls < target else { return }
        await withCheckedContinuation { continuation in
            countWaiters.append((target, continuation))
        }
    }

    private func beginSleep() -> Int {
        let id = nextID
        nextID += 1
        totalCalls += 1
        notifyWaiters()
        return id
    }

    private func waitForResume(id: Int) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            if cancelledBeforeRegister.remove(id) != nil {
                cancelledCount += 1
                continuation.resume(throwing: CancellationError())
            } else {
                pending[id] = continuation
            }
        }
    }

    private func cancel(id: Int) {
        if let continuation = pending.removeValue(forKey: id) {
            cancelledCount += 1
            continuation.resume(throwing: CancellationError())
        } else {
            cancelledBeforeRegister.insert(id)
        }
    }

    private func notifyWaiters() {
        var remaining: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        for waiter in countWaiters {
            if totalCalls >= waiter.target {
                waiter.continuation.resume()
            } else {
                remaining.append(waiter)
            }
        }
        countWaiters = remaining
    }
}

private actor CountingUserStateStore: UserStateStore {
    private let backing = InMemoryUserStateStore()
    private(set) var allActiveSnoozesReadCount = 0

    func resetSnoozeReadCount() { allActiveSnoozesReadCount = 0 }

    func activeSnoozes(scope: WorkspaceScope, now: Date) async throws -> [SnoozedTask] {
        try await backing.activeSnoozes(scope: scope, now: now)
    }

    func allActiveSnoozes(now: Date) async throws -> [SnoozedTask] {
        allActiveSnoozesReadCount += 1
        return try await backing.allActiveSnoozes(now: now)
    }

    func recentlyExpiredSnoozes(scope: WorkspaceScope, within window: TimeInterval, now: Date) async throws
        -> [SnoozedTask]
    {
        try await backing.recentlyExpiredSnoozes(scope: scope, within: window, now: now)
    }

    func snooze(canonicalID: TaskCanonicalID, scope: WorkspaceScope, title: String, until: Date, now: Date)
        async throws
    {
        try await backing.snooze(canonicalID: canonicalID, scope: scope, title: title, until: until, now: now)
    }

    func unsnooze(canonicalID: TaskCanonicalID) async throws {
        try await backing.unsnooze(canonicalID: canonicalID)
    }

    func recordRankingDiagnostic(signalID: String, event: DiagnosticEvent, now: Date) async throws {
        try await backing.recordRankingDiagnostic(signalID: signalID, event: event, now: now)
    }

    func rankingDiagnostics() async throws -> [RankingDiagnosticRecord] {
        try await backing.rankingDiagnostics()
    }
}

private actor CountingActivityLogStore: ActivityLogStore {
    private let backing = InMemoryActivityLogStore()
    private(set) var recentEntriesReadCount = 0

    func resetReadCount() { recentEntriesReadCount = 0 }

    func append(_ entry: ActivityEntry) async {
        await backing.append(entry)
    }

    func recentEntries(filter: ActivityFilter, limit: Int) async throws -> [ActivityEntry] {
        recentEntriesReadCount += 1
        return try await backing.recentEntries(filter: filter, limit: limit)
    }

    func clearAll() async throws {
        try await backing.clearAll()
    }
}

private struct SwitchingTestAuthClient: GitHubAuthProviding {
    let nextToken: String
    let nextUser: AuthenticatedUser

    func requestDeviceCode(scopes: [String]) async throws -> DeviceCodeChallenge {
        DeviceCodeChallenge(
            deviceCode: "dev-code",
            userCode: "ABCD-1234",
            verificationURI: URL(string: "https://github.com/login/device")!,
            expiresAt: Date(timeIntervalSince1970: 1_765_100_900),
            pollIntervalSeconds: 1
        )
    }

    func pollDeviceTokenOnce(deviceCode: String) async throws -> DeviceTokenPollResult {
        .authorized(accessToken: nextToken, scopes: ["repo"])
    }

    func fetchAuthenticatedUser(token: String) async throws -> AuthenticatedUserResult {
        AuthenticatedUserResult(user: nextUser, grantedScopes: ["repo"])
    }

    func fetchOrganizations(token: String) async throws -> [WorkspaceSummary] { [] }
}

private actor EnrichmentPublished {
    private(set) var isPublished = false

    func markPublished() {
        isPublished = true
    }
}
