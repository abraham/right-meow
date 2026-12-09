import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage
import TestSupport
import Testing
import UI

@testable import AppComposition

@Suite("IntentTranslator")
struct IntentTranslatorTests {
    private let taskID = TaskCanonicalID("issue:acme-org/payments#884")

    private func submission(
        taskID: TaskCanonicalID?,
        mode: CopilotDelegationMode,
        repository: String = "acme-org/payments"
    ) -> CopilotDelegationSubmission {
        CopilotDelegationSubmission(
            taskID: taskID,
            mode: mode,
            targetRepository: repository,
            baseBranch: "main",
            model: "gpt-5.4",
            customAgent: "triage",
            instructionsOrPrompt: "Fix the webhook"
        )
    }

    @Test("Copilot lookups route to the bridge instead of AppCore")
    func copilotLookupsRouteToBridge() {
        #expect(
            IntentTranslator.route(for: .prepareCopilotDelegation(owner: "acme-org", repo: "payments"))
                == .prepareCopilotDelegation(owner: "acme-org", repo: "payments")
        )
        #expect(IntentTranslator.route(for: .loadCopilotRepositories) == .loadCopilotRepositories)
    }

    @Test("PR reviews pass straight through to AppCore")
    func reviewPassesThrough() {
        #expect(
            IntentTranslator.route(for: .submitPRReview(taskID: taskID, event: .requestChanges, body: "Needs tests"))
                == .core(.submitPRReview(taskID: taskID, event: .requestChanges, body: "Needs tests"))
        )
    }

    @Test("Close/reopen requests pass straight through to AppCore")
    func closeReasonsMap() {
        #expect(
            IntentTranslator.route(for: .confirmCloseOrReopen(taskID: taskID, isClosing: true, reason: .notPlanned))
                == .core(.closeOrReopenTask(taskID: taskID, isClosing: true, issueReason: .notPlanned))
        )
        #expect(
            IntentTranslator.route(for: .confirmCloseOrReopen(taskID: taskID, isClosing: false, reason: nil))
                == .core(.closeOrReopenTask(taskID: taskID, isClosing: false, issueReason: nil))
        )
    }

    @Test("Merge option lookups route to the bridge; confirmed merges pass through to AppCore")
    func mergeRoutes() {
        let taskID = TaskCanonicalID("pr:acme-org/payments#418")
        #expect(
            IntentTranslator.route(
                for: .preparePullRequestMerge(taskID: taskID, owner: "acme-org", repo: "payments", number: 418))
                == .preparePullRequestMerge(taskID: taskID, owner: "acme-org", repo: "payments", number: 418)
        )
        #expect(
            IntentTranslator.route(for: .confirmMerge(taskID: taskID, method: .rebase, expectedHeadSHA: "abc123"))
                == .core(.mergePullRequest(taskID: taskID, method: .rebase, expectedHeadSHA: "abc123"))
        )
        #expect(
            IntentTranslator.route(for: .approveWorkflows(taskID: taskID))
                == .core(.approveWorkflows(taskID: taskID))
        )
        #expect(IntentTranslator.route(for: .unskipAllTasks) == .core(.unskipAllTasks))
    }

    @Test("Assigning an issue to Copilot carries every sheet field")
    func assignIssueCarriesFields() {
        let route = IntentTranslator.route(
            for: .submitCopilotDelegation(submission(taskID: taskID, mode: .assignIssue(issueNumber: 884)))
        )
        #expect(
            route
                == .core(
                    .assignIssueToCopilot(
                        taskID: taskID,
                        assignment: CopilotIssueAssignment(
                            targetRepo: "acme-org/payments",
                            baseBranch: "main",
                            customInstructions: "Fix the webhook",
                            customAgent: "triage",
                            model: "gpt-5.4"
                        )
                    )
                )
        )
    }

    @Test("Assigning without a selected issue is rejected visibly and keeps the draft")
    func assignWithoutTaskIsRejected() {
        let route = IntentTranslator.route(
            for: .submitCopilotDelegation(submission(taskID: nil, mode: .assignIssue(issueNumber: 884)))
        )
        guard case .core(.rejectInvalidRequest(_, let message, let draft)) = route else {
            Issue.record("Expected rejectInvalidRequest, got \(route)")
            return
        }
        #expect(message.contains("No issue"))
        #expect(draft == "Fix the webhook")
    }

    @Test("Standalone Copilot task splits owner/repo and requests a pull request")
    func standaloneTaskSplitsRepository() {
        let route = IntentTranslator.route(
            for: .submitCopilotDelegation(submission(taskID: nil, mode: .standaloneTask))
        )
        #expect(
            route
                == .core(
                    .startStandaloneCopilotTask(
                        owner: "acme-org",
                        repo: "payments",
                        request: StartCopilotTaskRequest(
                            prompt: "Fix the webhook",
                            baseRef: "main",
                            model: "gpt-5.4",
                            customAgent: "triage",
                            createPullRequest: true
                        )
                    )
                )
        )
    }

    @Test(
        "Malformed repositories are rejected visibly instead of becoming a refresh",
        arguments: ["", "payments", "acme-org/", "/payments", "acme-org/payments/extra", "acme-org//payments"]
    )
    func malformedRepositoryIsRejected(repository: String) {
        let route = IntentTranslator.route(
            for: .submitCopilotDelegation(submission(taskID: nil, mode: .standaloneTask, repository: repository))
        )
        guard case .core(.rejectInvalidRequest(_, let message, let draft)) = route else {
            Issue.record("Expected rejectInvalidRequest for '\(repository)', got \(route)")
            return
        }
        #expect(message.contains("owner/name"))
        #expect(draft == "Fix the webhook")
    }
}

@Suite("DisplaySnapshotMapper")
struct DisplaySnapshotMapperTests {
    private let now = Date(timeIntervalSince1970: 1_796_558_400)
    private let scope = WorkspaceScope.organization(login: "acme-org")
    private let builder = DisplaySnapshotBuilder()
    private let mapper = DisplaySnapshotMapper()

    private func makeRankedPR() -> RankedTask {
        RankedTask(
            item: TaskItem(
                canonicalID: TaskCanonicalID("pr:acme-org/payments#418"),
                repoOwner: "acme-org",
                repoName: "payments",
                kind: .pullRequest,
                number: 418,
                title: "Fix race",
                url: URL(string: "https://github.com/acme-org/payments/pull/418")!,
                authorLogin: "sara",
                sources: [.reviewRequestedDirectly],
                updatedAt: now.addingTimeInterval(-3_600)
            ),
            deterministicScore: 80
        )
    }

    @Test("Focused detail fields reach the focus card builder")
    func focusedDetailIsForwarded() {
        let ranked = makeRankedPR()
        let metadata = LoadMetadata(isRefreshing: true, lastUpdated: now, isFromCache: true)
        let core = AppCoreSnapshot(
            workspace: WorkspaceCoreState(
                activeScope: scope,
                loadState: .success(
                    FocusQueueState(scope: scope, rankedTasks: [ranked], snoozedCount: 2), metadata: metadata),
                focusedDetail: FocusedTaskDetailCore(
                    taskID: ranked.id,
                    headRefName: "fix-race",
                    baseRefName: "main",
                    failingCheckNames: ["lint", "unit"],
                    latestCommentAuthor: "sara",
                    latestCommentBody: "Ping",
                    latestCommentUpdatedAt: now,
                    bodyMarkdown: "**Body**",
                    authorLogin: "alice",
                    initiatorRole: .reviewRequested,
                    initiatorLogin: "bob"
                )
            )
        )

        let expectedQueue = builder.buildFocusQueue(
            scope: scope,
            rankedTasks: [ranked],
            snoozedCount: 2,
            focusedDetail: FocusedTaskDetailInput(
                headRefName: "fix-race",
                baseRefName: "main",
                failingCheckNames: ["lint", "unit"],
                latestCommentAuthor: "sara",
                latestCommentBody: "Ping",
                latestCommentUpdatedAt: now,
                bodyMarkdown: "**Body**",
                authorLogin: "alice",
                initiatorRole: .reviewRequested,
                initiatorLogin: "bob"
            ),
            now: now
        )

        let display = mapper.displaySnapshot(from: core, now: now)
        #expect(display.workspaceState == .success(expectedQueue, metadata: metadata))
        #expect(display.activeScope == scope)
    }

    @Test("Workspace failures keep the previous queue, error copy, and retry descriptor")
    func failureKeepsPreviousQueue() {
        let ranked = makeRankedPR()
        let retry = RetryDescriptor(label: "Retry", kind: .refresh)
        let core = AppCoreSnapshot(
            workspace: WorkspaceCoreState(
                activeScope: scope,
                loadState: .failure(
                    WorkspaceErrorDisplay(title: "Offline", message: "Check your connection"),
                    previous: FocusQueueState(scope: scope, rankedTasks: [ranked]),
                    retry: retry
                )
            )
        )

        let display = mapper.displaySnapshot(from: core, now: now)
        let expectedPrevious = builder.buildFocusQueue(scope: scope, rankedTasks: [ranked], snoozedCount: 0, now: now)
        #expect(
            display.workspaceState
                == .failure(
                    UIErrorDisplay(title: "Offline", message: "Check your connection"),
                    previous: expectedPrevious,
                    retry: retry
                )
        )
    }

    @Test("Snoozed tasks are labeled with their workspace title")
    func snoozedTasksCarryScopeTitle() {
        let core = AppCoreSnapshot(
            snoozedTasks: [
                SnoozedTask(
                    canonicalID: TaskCanonicalID("issue:abraham/dotfiles#3"),
                    scope: .personal(ownerLogin: "abraham"),
                    title: "Tidy zshrc",
                    snoozedAt: now,
                    snoozedUntil: now.addingTimeInterval(3_600)
                )
            ]
        )

        let items = mapper.displaySnapshot(from: core, now: now).snoozedItems
        #expect(items.map(\.title) == ["Tidy zshrc"])
        #expect(items.map(\.scopeTitle) == ["Personal (abraham)"])
    }

    @Test("DisplaySnapshotMapper formats live, degraded, paused, and unavailable Event Streams with focused PR first")
    func eventStreamsSnapshotMapping() {
        let pr1 = ActiveEventStream(
            id: TaskCanonicalID("pr:acme-org/payments#10"),
            repositoryFullName: "acme-org/payments",
            prNumber: 10,
            title: "Secondary PR",
            url: URL(string: "https://github.com/acme-org/payments/pull/10")!,
            subscriptionID: "sub-10",
            connectionState: .connected,
            connectedAt: now.addingTimeInterval(-300),
            expiresAt: now.addingTimeInterval(36_000),
            isFocusedTask: false
        )
        let pr2Focused = ActiveEventStream(
            id: TaskCanonicalID("pr:acme-org/payments#20"),
            repositoryFullName: "acme-org/payments",
            prNumber: 20,
            title: "Focused PR",
            url: URL(string: "https://github.com/acme-org/payments/pull/20")!,
            subscriptionID: "sub-20",
            connectionState: .connected,
            connectedAt: now.addingTimeInterval(-120),
            expiresAt: now.addingTimeInterval(72_000),
            lastEventAt: now.addingTimeInterval(-90),
            lastEventType: .pullRequestCheckSuiteStatusChanged,
            isFocusedTask: true
        )

        let liveDisplay = mapper.displaySnapshot(
            from: AppCoreSnapshot(
                eventStreams: EventStreamsCoreState(
                    availability: .available,
                    maxConcurrentStreams: 5,
                    streams: [pr1, pr2Focused]
                )
            ),
            now: now
        ).eventStreams
        #expect(liveDisplay.tone == .live)
        #expect(liveDisplay.badgeText == "2")
        #expect(liveDisplay.slotSummary == "2 / 5 active")
        #expect(liveDisplay.streams.map(\.referenceLabel) == ["acme-org/payments#20", "acme-org/payments#10"])
        #expect(liveDisplay.streams.first?.isFocusedTask == true)
        #expect(liveDisplay.streams.first?.statusText.contains("1m ago") == true)

        let previewUnavailable = mapper.displaySnapshot(
            from: AppCoreSnapshot(
                eventStreams: EventStreamsCoreState(availability: .previewNotEnabled)
            ),
            now: now
        ).eventStreams
        #expect(previewUnavailable.tone == .unavailable)
        #expect(previewUnavailable.badgeText == nil)
        #expect(previewUnavailable.docsURL == EventStreamsSnapshot.previewDocsURL)

        let disabledByUser = mapper.displaySnapshot(
            from: AppCoreSnapshot(
                eventStreams: EventStreamsCoreState(
                    availability: .disabled,
                    pauseReason: .disabledByUser
                )
            ),
            now: now
        ).eventStreams
        #expect(disabledByUser.tone == .paused)
        #expect(disabledByUser.canQuickEnable)

        let limitDegraded = mapper.displaySnapshot(
            from: AppCoreSnapshot(
                eventStreams: EventStreamsCoreState(
                    availability: .available,
                    maxConcurrentStreams: 5,
                    streams: [pr2Focused],
                    limitReached: true
                )
            ),
            now: now
        ).eventStreams
        #expect(limitDegraded.tone == .warning)
        #expect(limitDegraded.limitReached)
    }
}

@Suite("AppCoreBridge")
struct AppCoreBridgeTests {
    @Test("Pre-startup lifecycle events are buffered and applied instead of dropped, and shutdown is idempotent")
    func preStartupLifecycleBufferingAndIdempotentShutdown() async throws {
        let now = Date(timeIntervalSince1970: 1_796_558_400)
        let suite = "com.abraham.right-meow.bridge.\(UUID().uuidString)"
        let prefs = UserDefaultsPreferencesStore(suiteName: suite)
        await prefs.resetToDefaults()

        let cache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let tokenStore = InMemoryTokenStore(
            initialSession: AuthSession(
                accessToken: "test-token",
                user: AuthenticatedUser(login: "abraham"),
                scopes: ["repo"],
                createdAt: now
            )
        )
        let streamingTransport = FakeHTTPStreamingTransport(responses: [])
        let httpTransport = FakeHTTPTransport(responses: [
            HTTPResponse(statusCode: 200, headers: [:], body: Data(#"{"data":{}}"#.utf8))
        ])

        let gate = StartupGate()
        let bridge = AppCoreBridge()
        let uiStore = await MainActor.run {
            AppUIStore { intent in
                bridge.enqueue(intent)
            }
        }

        // Start bridge in background, pausing inside makeDependencies so we can enqueue lifecycle events pre-ready.
        let startTask = Task.detached {
            await bridge.start(attaching: uiStore) {
                await gate.wait()
                return AppDependencies(
                    configuration: AppConfiguration(oauthClientID: "test", enableBackgroundPolling: true),
                    transport: httpTransport,
                    streamingTransport: streamingTransport,
                    cacheStore: cache,
                    validatorStore: cache,
                    blobStore: InMemoryArtifactBlobStore(),
                    userStateStore: userDB,
                    activityLogStore: userDB,
                    tokenStore: tokenStore,
                    preferencesStore: prefs,
                    urlOpener: RecordingSystemIO(),
                    clipboardCopier: RecordingSystemIO(),
                    now: { now }
                )
            }
        }

        // Wait briefly for startEventWorker() to begin, then enqueue offline BEFORE dependencies finish loading.
        try? await Task.sleep(for: .milliseconds(30))
        bridge.enqueueLifecycle(.networkChanged(isOnline: false))
        try? await Task.sleep(for: .milliseconds(30))

        await gate.open()
        await startTask.value

        let deadline = ContinuousClock.now + .seconds(2)
        var reachedOfflinePause = false
        while ContinuousClock.now < deadline {
            let title = await MainActor.run { uiStore.eventStreams.statusTitle }
            if title == "Paused (Offline)" {
                reachedOfflinePause = true
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(reachedOfflinePause)
        #expect(await streamingTransport.requests.isEmpty)

        // Calling shutdown repeatedly is safe and idempotent.
        await bridge.shutdown()
        await bridge.shutdown()
        await prefs.resetToDefaults()
    }

    @Test("Stream-only updates reuse cached workspace snapshot without rebuilding focus queue formatting")
    func streamOnlyUpdatesReuseWorkspaceSnapshot() async throws {
        let initialTime = Date(timeIntervalSince1970: 1_796_558_400)
        let clock = TestClock(initialTime)
        let suite = "com.abraham.right-meow.bridge-incremental.\(UUID().uuidString)"
        let prefs = UserDefaultsPreferencesStore(suiteName: suite)
        await prefs.resetToDefaults()

        let cache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let pr = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#7"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 7,
            title: "Keep incremental updates fast",
            url: URL(string: "https://github.com/abraham/right-meow/pull/7")!,
            authorLogin: "abraham",
            sources: [.authoredPR],
            isOpen: true,
            updatedAt: initialTime.addingTimeInterval(-120)
        )
        try await cache.applySourceSync(
            accountLogin: "abraham",
            scope: .personal(ownerLogin: "abraham"),
            sourceKind: .authoredPR,
            items: [pr],
            syncMeta: SourceSyncMetadata(
                status: .ok,
                attemptedAt: initialTime,
                succeededAt: initialTime,
                httpStatus: 200
            )
        )

        let tokenStore = InMemoryTokenStore(
            initialSession: AuthSession(
                accessToken: "test-token",
                user: AuthenticatedUser(login: "abraham"),
                scopes: ["repo"],
                createdAt: initialTime
            )
        )
        let httpTransport = FakeHTTPTransport(responses: [
            HTTPResponse(statusCode: 200, headers: [:], body: Data(#"{"data":{}}"#.utf8))
        ])
        let streamingTransport = FakeHTTPStreamingTransport(responses: [])

        let bridge = AppCoreBridge()
        let uiStore = await MainActor.run {
            AppUIStore { intent in bridge.enqueue(intent) }
        }

        await bridge.start(attaching: uiStore) {
            AppDependencies(
                configuration: AppConfiguration(oauthClientID: "test", enableBackgroundPolling: true),
                transport: httpTransport,
                streamingTransport: streamingTransport,
                cacheStore: cache,
                validatorStore: cache,
                blobStore: InMemoryArtifactBlobStore(),
                userStateStore: userDB,
                activityLogStore: userDB,
                tokenStore: tokenStore,
                preferencesStore: prefs,
                urlOpener: RecordingSystemIO(),
                clipboardCopier: RecordingSystemIO(),
                now: { clock.now() }
            )
        }

        // Wait until the initial workspace sync settles (not just the SWR loading frame).
        let deadline = ContinuousClock.now + .seconds(2)
        var initialAgeText: String?
        while ContinuousClock.now < deadline {
            initialAgeText = await MainActor.run {
                if case .success(let queue, let metadata) = uiStore.workspaceState, !metadata.isRefreshing {
                    return queue.focusedCard?.relativeUpdatedText
                }
                return nil
            }
            if initialAgeText != nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        // Let any initial Event Streams availability probe settle before advancing the clock.
        try? await Task.sleep(for: .milliseconds(50))
        let baselineAge = try #require(initialAgeText)

        // Advance clock by 2 hours, then trigger a stream-only lifecycle transition (offline).
        // Because AppCoreBridge reuses the cached FocusQueueSnapshot, relativeUpdatedText must remain unchanged
        // while eventStreams updates to "Paused (Offline)".
        clock.advance(by: 7_200)
        bridge.enqueueLifecycle(.networkChanged(isOnline: false))

        let offlineDeadline = ContinuousClock.now + .seconds(2)
        var reachedOffline = false
        while ContinuousClock.now < offlineDeadline {
            if await MainActor.run(body: { uiStore.eventStreams.statusTitle }) == "Paused (Offline)" {
                reachedOffline = true
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(reachedOffline)

        let afterAge: String? = await MainActor.run {
            if case .success(let queue, _) = uiStore.workspaceState {
                return queue.focusedCard?.relativeUpdatedText
            }
            return nil
        }
        #expect(afterAge == baselineAge)

        await bridge.shutdown()
        await prefs.resetToDefaults()
    }
}

private actor StartupGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters {
            waiter.resume()
        }
        waiters.removeAll()
    }
}

@Suite("AppDependencies")
struct AppDependenciesTests {
    @Test("Resolves appVersion from bundle Info.plist and falls back when empty or missing")
    func resolveAppVersionFromBundle() {
        #expect(AppDependencies.resolveAppVersion(bundleValue: "0.2.0") == "0.2.0")
        #expect(AppDependencies.resolveAppVersion(bundleValue: "  1.4.3 \n") == "1.4.3")
        #expect(AppDependencies.resolveAppVersion(bundleValue: nil) == AppVersion.fallback)
        #expect(AppDependencies.resolveAppVersion(bundleValue: "   ") == AppVersion.fallback)
    }

    @Test("Production wiring propagates bundleVersion into AppConfiguration")
    func productionPropagatesBundleVersion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rm-version-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dependencies = try AppDependencies.production(
            paths: StoragePaths.temporary(root: root),
            environment: [:],
            bundleClientID: nil,
            bundleVersion: "0.3.0"
        )
        #expect(dependencies.configuration.appVersion == "0.3.0")
    }
}
