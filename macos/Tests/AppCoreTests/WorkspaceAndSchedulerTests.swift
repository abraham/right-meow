import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage
import TestSupport
import Testing

private actor StateRecorder {
    private(set) var states: [WorkspaceCoreState] = []
    func record(_ state: WorkspaceCoreState) {
        states.append(state)
    }
}

private actor Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false

    func wait() async {
        if opened { return }
        await withCheckedContinuation { cont in
            self.continuation = cont
        }
    }

    func open() {
        opened = true
        continuation?.resume()
        continuation = nil
    }
}

@Suite("WorkspaceCoordinator & SyncScheduler Tests")
struct WorkspaceAndSchedulerTests {
    private func makeTask(
        owner: String = "abraham",
        repo: String = "right-meow",
        number: Int,
        title: String,
        sources: Set<TaskSource> = [.assignedIssue],
        prHealth: PRHealth? = nil,
        copilotState: CopilotSessionState? = nil,
        now: Date
    ) -> TaskItem {
        let isPR = prHealth != nil
        return TaskItem(
            canonicalID: TaskCanonicalID(
                "\(isPR ? "pr" : "issue"):\(owner.lowercased())/\(repo.lowercased())#\(number)"),
            repoOwner: owner,
            repoName: repo,
            kind: isPR ? .pullRequest : .issue,
            number: number,
            title: title,
            url: URL(string: "https://github.com/\(owner)/\(repo)/\(isPR ? "pull" : "issues")/\(number)")!,
            authorLogin: owner,
            sources: sources,
            updatedAt: now,
            prHealth: prHealth,
            copilotState: copilotState
        )
    }

    @Test(
        "SWR immediately renders cached task with isRefreshing=true before live network completes, then prunes ghosts")
    func swrCachedRenderAndGhostCleanup() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.ws.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        // Pre-seed cache with old issue #10.
        let cachedOld = makeTask(number: 10, title: "Old cached issue", now: now.addingTimeInterval(-300))
        try await cacheDB.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .assignedIssue,
            items: [cachedOld],
            syncMeta: SourceSyncMetadata(
                attemptedAt: now.addingTimeInterval(-300), succeededAt: now.addingTimeInterval(-300))
        )

        let gate = Gate()
        let freshNew = makeTask(number: 42, title: "Brand new issue", now: now)
        let syncClient = StubGitHubSyncClient(
            workHandler: { _, _ in
                await gate.wait()
                return WorkspaceWorkBatch(assignedIssues: [freshNew])
            }
        )
        let recorder = StateRecorder()
        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            preferencesStore: prefs,
            now: { now },
            observer: { await recorder.record($0) }
        )

        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")

        // First emitted state must immediately serve cached #10 with isRefreshing == true!
        let initialStates = await recorder.states
        #expect(initialStates.count == 1)
        if case .success(let queue, let meta) = initialStates[0].loadState {
            #expect(meta.isRefreshing == true)
            #expect(meta.isFromCache == true)
            #expect(queue.focusedTask?.item.number == 10)
        } else {
            Issue.record("Expected immediate SWR .success(isRefreshing: true), got \(initialStates[0].loadState)")
        }

        // Release network -> live sync completes, #10 is garbage-collected, #42 is focused!
        await gate.open()
        await coordinator.waitForActiveSync()

        let finalState = await coordinator.currentState()
        if case .success(let queue, let meta) = finalState.loadState {
            #expect(meta.isRefreshing == false)
            #expect(queue.rankedTasks.map(\.item.number) == [42])
        } else {
            Issue.record("Expected final .success, got \(finalState.loadState)")
        }

        await prefs.resetToDefaults()
    }

    @Test(
        "Rate-limited notifications and 404 Copilot tasks surface visible partial warnings while healthy GraphQL work renders"
    )
    func partialWarningsDegradeGracefully() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let scope = WorkspaceScope.organization(login: "acme-org")
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.partial.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        let issue = makeTask(owner: "acme-org", repo: "api", number: 700, title: "Healthy GraphQL issue", now: now)
        let syncClient = StubGitHubSyncClient(
            workHandler: { _, _ in WorkspaceWorkBatch(assignedIssues: [issue]) },
            notificationsHandler: { _ in
                throw GitHubAPIError.rateLimited(
                    resource: "core", resetAt: now.addingTimeInterval(600), isSecondary: false)
            },
            copilotHandler: { _, _ in
                throw GitHubAPIError.notFound(path: "GET /agents/tasks")
            }
        )

        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            preferencesStore: prefs,
            now: { now }
        )
        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()

        let finalState = await coordinator.currentState()
        if case .success(let queue, let meta) = finalState.loadState {
            #expect(queue.focusedTask?.item.number == 700)
            #expect(meta.partialWarnings.count == 2)
            #expect(
                meta.partialWarnings.contains { $0.source == "notifications" && $0.message.contains("rate-limited") })
            #expect(meta.partialWarnings.contains { $0.source == "copilot_tasks" })
        } else {
            Issue.record("Expected degraded .success with partial warnings, got \(finalState.loadState)")
        }

        await prefs.resetToDefaults()
    }

    @Test(
        "304 Not Modified advances each conditional source's next poll by its own interval, so background refreshes skip both"
    )
    func notModifiedAdvancesNextPollPerSource() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let scope = WorkspaceScope.organization(login: "acme-org")
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.304.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        let notificationsKey = "global|notifications"
        let copilotKey = "\(scope.scopeKey)|copilot_tasks"
        try await cacheDB.upsert(
            HTTPValidatorRecord(
                cacheKey: notificationsKey,
                scopeKey: "global",
                sourceKind: .notifications,
                requestFingerprint: "GET /notifications",
                lastModified: "Tue, 14 Nov 2023 22:00:00 GMT",
                pollIntervalSeconds: 30,
                fetchedAt: now.addingTimeInterval(-600),
                nextEligibleAt: now.addingTimeInterval(-540)
            )
        )
        try await cacheDB.upsert(
            HTTPValidatorRecord(
                cacheKey: copilotKey,
                scopeKey: scope.scopeKey,
                sourceKind: .copilotTasks,
                requestFingerprint: "GET /agents/tasks",
                etag: "\"tasks-1\"",
                pollIntervalSeconds: 15,
                fetchedAt: now.addingTimeInterval(-600),
                nextEligibleAt: now.addingTimeInterval(-585)
            )
        )

        let syncClient = StubGitHubSyncClient(
            notificationsHandler: { validator in
                #expect(validator?.lastModified == "Tue, 14 Nov 2023 22:00:00 GMT")
                return .notModified
            },
            copilotHandler: { _, validator in
                #expect(validator?.etag == "\"tasks-1\"")
                return .notModified
            }
        )
        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            preferencesStore: prefs,
            now: { now }
        )
        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()

        let notifications = try #require(try await cacheDB.validator(for: notificationsKey))
        #expect(notifications.fetchedAt == now)
        #expect(notifications.nextEligibleAt == now.addingTimeInterval(60))  // X-Poll-Interval floor of 60s
        #expect(notifications.lastModified == "Tue, 14 Nov 2023 22:00:00 GMT")

        let copilot = try #require(try await cacheDB.validator(for: copilotKey))
        #expect(copilot.fetchedAt == now)
        #expect(copilot.nextEligibleAt == now.addingTimeInterval(15))
        #expect(copilot.etag == "\"tasks-1\"")

        await coordinator.refresh(trigger: .background)
        await coordinator.waitForActiveSync()
        #expect(await syncClient.notificationsCallCount == 1)
        #expect(await syncClient.copilotCallCount == 1)

        await prefs.resetToDefaults()
    }

    @Test("Copilot task decoding failure includes details in partial warning and records an Activity Log error entry")
    func copilotDecodingFailureLogsDetails() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(
            suiteName: "com.abraham.right-meow.copilot-decode.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        actor ActivityCollector {
            private(set) var entries: [ActivityEntry] = []
            func append(_ entry: ActivityEntry) { entries.append(entry) }
        }
        let collector = ActivityCollector()

        let issue = makeTask(owner: "abraham", repo: "right-meow", number: 42, title: "Healthy PR", now: now)
        let syncClient = StubGitHubSyncClient(
            workHandler: { _, _ in WorkspaceWorkBatch(assignedIssues: [issue]) },
            copilotHandler: { _, _ in
                throw GitHubAPIError.decoding(
                    endpoint: "GET /agents/tasks",
                    message: "Missing key 'login' at tasks[0].repository.owner"
                )
            }
        )

        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            preferencesStore: prefs,
            onActivityEntry: { await collector.append($0) },
            now: { now }
        )
        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()

        let finalState = await coordinator.currentState()
        guard case .success(_, let meta) = finalState.loadState else {
            Issue.record("Expected degraded .success, got \(finalState.loadState)")
            return
        }
        let warning = try #require(meta.partialWarnings.first { $0.source == "copilot_tasks" })
        #expect(warning.message.contains("Missing key 'login'"))

        let entries = await collector.entries
        let errorEntry = try #require(entries.first { $0.endpointOrAction == "GET /agents/tasks" })
        #expect(errorEntry.outcome == .error)
        #expect(errorEntry.redactedDetails?.contains("Missing key 'login'") == true)

        await prefs.resetToDefaults()
    }

    @Test("A failed local read keeps the previous queue behind a retryable failure instead of showing an empty queue")
    func localReadFailureIsNotAnEmptyQueue() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.read-fail.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        actor FailableUserStateStore: UserStateStore {
            private let base = InMemoryUserStateStore()
            private var failReads = false
            func setFailReads(_ fail: Bool) { failReads = fail }
            func activeSnoozes(scope: WorkspaceScope, now: Date) async throws -> [SnoozedTask] {
                if failReads { throw CocoaError(.fileReadCorruptFile) }
                return try await base.activeSnoozes(scope: scope, now: now)
            }
            func allActiveSnoozes(now: Date) async throws -> [SnoozedTask] {
                try await base.allActiveSnoozes(now: now)
            }
            func recentlyExpiredSnoozes(scope: WorkspaceScope, within window: TimeInterval, now: Date) async throws
                -> [SnoozedTask]
            {
                if failReads { throw CocoaError(.fileReadCorruptFile) }
                return try await base.recentlyExpiredSnoozes(scope: scope, within: window, now: now)
            }
            func snooze(canonicalID: TaskCanonicalID, scope: WorkspaceScope, title: String, until: Date, now: Date)
                async throws
            {
                try await base.snooze(canonicalID: canonicalID, scope: scope, title: title, until: until, now: now)
            }
            func unsnooze(canonicalID: TaskCanonicalID) async throws {
                try await base.unsnooze(canonicalID: canonicalID)
            }
            func recordRankingDiagnostic(signalID: String, event: DiagnosticEvent, now: Date) async throws {
                try await base.recordRankingDiagnostic(signalID: signalID, event: event, now: now)
            }
            func rankingDiagnostics() async throws -> [RankingDiagnosticRecord] {
                try await base.rankingDiagnostics()
            }
        }
        actor ActivityCollector {
            private(set) var entries: [ActivityEntry] = []
            func append(_ entry: ActivityEntry) { entries.append(entry) }
        }
        let userStore = FailableUserStateStore()
        let collector = ActivityCollector()
        let issue = makeTask(number: 42, title: "Cached issue", now: now)
        let coordinator = WorkspaceCoordinator(
            syncClient: StubGitHubSyncClient(workHandler: { _, _ in WorkspaceWorkBatch(assignedIssues: [issue]) }),
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userStore,
            preferencesStore: prefs,
            onActivityEntry: { await collector.append($0) },
            now: { now }
        )
        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()

        await userStore.setFailReads(true)
        await coordinator.rerankLocally()

        let state = await coordinator.currentState()
        guard case .failure(let display, let previous, let retry) = state.loadState else {
            Issue.record("Expected .failure, got \(state.loadState)")
            return
        }
        #expect(display.title == "Couldn't read cached tasks")
        #expect(previous?.focusedTask?.item.number == 42)
        #expect(retry.kind == .refresh)
        let entry = try #require(await collector.entries.first { $0.endpointOrAction == "Read local task cache" })
        #expect(entry.outcome == .error)

        await prefs.resetToDefaults()
    }

    @Test("Cold fatal SAML SSO failure across all sources emits .failure with .openSSO retry descriptor")
    func coldFatalSSOFailure() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let ssoURL = URL(string: "https://github.com/orgs/corp/sso?authorization_request=xyz")!
        let scope = WorkspaceScope.organization(login: "corp")
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.sso.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        let syncClient = StubGitHubSyncClient(
            workHandler: { _, _ in throw GitHubAPIError.ssoRequired(organization: "corp", authorizationURL: ssoURL) },
            notificationsHandler: { _ in
                throw GitHubAPIError.ssoRequired(organization: "corp", authorizationURL: ssoURL)
            },
            copilotHandler: { _, _ in throw GitHubAPIError.ssoRequired(organization: "corp", authorizationURL: ssoURL) }
        )

        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            preferencesStore: prefs,
            now: { now }
        )
        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()

        if case .failure(let err, let previous, let retry) = await coordinator.currentState().loadState {
            #expect(previous == nil)
            #expect(err.title.contains("SSO"))
            #expect(retry.kind == .openSSO(ssoURL))
        } else {
            Issue.record("Expected fatal .failure with .openSSO")
        }

        await prefs.resetToDefaults()
    }

    @Test("Focus pin keeps active task at #1 when a higher-scoring task arrives during background refresh")
    func focusPinProtectsActiveAction() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.pin.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        let issue1 = makeTask(number: 1, title: "Currently composing on #1", now: now)
        let urgentCopilot = makeTask(number: 2, title: "Urgent Copilot task", copilotState: .waitingForUser, now: now)

        let syncClient = StubGitHubSyncClient(
            workHandler: { _, _ in WorkspaceWorkBatch(assignedIssues: [issue1]) }
        )
        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            preferencesStore: prefs,
            isFocusPinned: { true },
            now: { now }
        )

        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()

        // Background refresh brings higher-scoring task #2 while user is composing on #1.
        await syncClient.setWorkHandler { _, _ in WorkspaceWorkBatch(assignedIssues: [issue1, urgentCopilot]) }
        await coordinator.refresh(trigger: .background)
        await coordinator.waitForActiveSync()

        if case .success(let queue, _) = await coordinator.currentState().loadState {
            #expect(queue.focusedTask?.item.number == 1)
            #expect(queue.rankedTasks.count == 2)
        } else {
            Issue.record("Expected pinned .success state")
        }

        await prefs.resetToDefaults()
    }

    @Test("SyncScheduler enforces 10s foreground debounce, 15s active Copilot cadence, and local snooze wakeup")
    func schedulerDebounceCopilotAndSnoozeWake() async {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = TestClock(start)
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.sched.\(UUID().uuidString)")
        await prefs.resetToDefaults()
        _ = await prefs.update { $0.autoRefreshSeconds = 60 }

        let refreshCounter = CallCounter()
        let snoozeCounter = CallCounter()
        let copilotFlag = CallCounter()  // 0 = false, >0 = true

        let scheduler = SyncScheduler(
            preferencesStore: prefs,
            onBackgroundRefresh: { await refreshCounter.increment() },
            onSnoozeWake: { await snoozeCounter.increment() },
            hasActiveCopilotSession: { await copilotFlag.count > 0 },
            earliestSnoozeWakeDate: {
                // Snooze wakes 25s after start.
                start.addingTimeInterval(25)
            },
            sleep: { seconds in
                clock.advance(by: seconds)
            },
            now: {
                // Synchronous snapshot safe for testing via non-blocking advance pattern:
                // Using start offset via dedicated test helper below.
                start
            }
        )

        // Check nextTickPlan: snooze wakes in 25s (< 60s poll) -> isSnoozeWakeOnly == true!
        let snoozePlan = await scheduler.nextTickPlan()
        #expect(snoozePlan.isSnoozeWakeOnly == true)
        #expect(snoozePlan.delaySeconds == 25)

        // When Copilot is active (15s < 25s snooze), poll interval tightens to 15s!
        await copilotFlag.increment()
        let copilotPlan = await scheduler.nextTickPlan()
        #expect(copilotPlan.isSnoozeWakeOnly == false)
        #expect(copilotPlan.delaySeconds == 15)

        // Verify foreground debounce with a stateful date box.
        let dateBox = TestClock(start)
        let debouncedRefreshCount = CallCounter()
        let debouncedScheduler = SyncScheduler(
            preferencesStore: prefs,
            onBackgroundRefresh: { await debouncedRefreshCount.increment() },
            onSnoozeWake: {},
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            now: { dateBox.now() }
        )
        await debouncedScheduler.setAuthenticated(true)

        await debouncedScheduler.handleLifecycle(.didBecomeActive)
        #expect(await debouncedRefreshCount.count == 1)

        // 5s later -> debounced!
        dateBox.advance(by: 5)
        await debouncedScheduler.handleLifecycle(.didBecomeActive)
        #expect(await debouncedRefreshCount.count == 1)

        // +6s (11s total) -> allowed!
        dateBox.advance(by: 6)
        await debouncedScheduler.handleLifecycle(.didWakeFromSleep)
        #expect(await debouncedRefreshCount.count == 2)

        // Offline -> no refresh on foreground.
        dateBox.advance(by: 20)
        await debouncedScheduler.handleLifecycle(.networkChanged(isOnline: false))
        await debouncedScheduler.handleLifecycle(.didBecomeActive)
        #expect(await debouncedRefreshCount.count == 2)

        // Back online -> immediate debounced refresh fires!
        await debouncedScheduler.handleLifecycle(.networkChanged(isOnline: true))
        #expect(await debouncedRefreshCount.count == 3)

        // Sleep + background wake -> must not refresh while inactive; becomes eligible on foreground.
        dateBox.advance(by: 20)
        await debouncedScheduler.handleLifecycle(.willSleep)
        await debouncedScheduler.handleLifecycle(.didResignActive)
        await debouncedScheduler.handleLifecycle(.didWakeFromSleep)
        #expect(await debouncedRefreshCount.count == 3)

        await debouncedScheduler.handleLifecycle(.didBecomeActive)
        #expect(await debouncedRefreshCount.count == 4)

        await debouncedScheduler.stop()
        await scheduler.stop()
        await prefs.resetToDefaults()
        _ = clock.now()
        _ = await refreshCounter.count
        _ = await snoozeCounter.count
    }

    @Test("Monotonic epoch cancellation discards stale workspace responses after rapid workspace switching")
    func monotonicEpochCancellationOnRapidSwitch() async throws {
        let personal = WorkspaceScope.personal(ownerLogin: "abraham")
        let org = WorkspaceScope.organization(login: "acme-org")
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let personalTask = TaskItem(
            canonicalID: TaskCanonicalID("issue:abraham/right-meow#101"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .issue,
            number: 101,
            title: "Stale Personal Issue",
            url: URL(string: "https://github.com/abraham/right-meow/issues/101")!,
            authorLogin: "sara",
            sources: [.assignedIssue],
            updatedAt: now
        )
        let orgTask = TaskItem(
            canonicalID: TaskCanonicalID("pr:acme-org/api#700"),
            repoOwner: "acme-org",
            repoName: "api",
            kind: .pullRequest,
            number: 700,
            title: "Active Org PR",
            url: URL(string: "https://github.com/acme-org/api/pull/700")!,
            authorLogin: "sara",
            sources: [.reviewRequestedDirectly],
            updatedAt: now
        )

        let slowPersonalGate = Gate()
        let syncClient = StubGitHubSyncClient(
            workHandler: { scope, _ in
                if scope == personal {
                    await slowPersonalGate.wait()
                    return WorkspaceWorkBatch(assignedIssues: [personalTask])
                }
                return WorkspaceWorkBatch(reviewRequestedPRs: [orgTask])
            }
        )

        let cache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.epoch.\(UUID().uuidString)")
        await prefs.resetToDefaults()
        let recorder = StateRecorder()

        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cache,
            validatorStore: cache,
            userStateStore: userDB,
            preferencesStore: prefs,
            now: { now },
            observer: { await recorder.record($0) }
        )

        // Start slow Personal load (epoch 1), then immediately switch to acme-org (epoch 2).
        await coordinator.selectWorkspace(
            personal,
            currentUserLogin: "abraham",
            workspaces: [WorkspaceSummary(scope: personal), WorkspaceSummary(scope: org)],
            trigger: .workspaceSwitch
        )
        await coordinator.selectWorkspace(
            org,
            currentUserLogin: "abraham",
            workspaces: [WorkspaceSummary(scope: personal), WorkspaceSummary(scope: org)],
            trigger: .workspaceSwitch
        )
        await coordinator.waitForActiveSync()

        // Release the slow epoch 1 response after epoch 2 has already settled.
        await slowPersonalGate.open()
        try await Task.sleep(for: .milliseconds(25))

        guard let finalState = await recorder.states.last else {
            Issue.record("Expected recorded workspace states")
            return
        }
        #expect(finalState.activeScope == org)
        if case .success(let queue, let meta) = finalState.loadState {
            #expect(!meta.isRefreshing)
            #expect(queue.scope == org)
            #expect(queue.focusedTask?.item.number == 700)
        } else {
            Issue.record("Expected settled acme-org .success state")
        }

        await prefs.resetToDefaults()
    }

    @Test("Lazy focused PR enrichment publishes focusedDetail on WorkspaceCoreState and clears it when task changes")
    func focusedPREnrichmentPublishesFocusedDetail() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let pr = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#418"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 418,
            title: "Fix race",
            url: URL(string: "https://github.com/abraham/right-meow/pull/418")!,
            authorLogin: "abraham",
            sources: [.authoredPR],
            updatedAt: now,
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .known(.conflicting),
                checksState: .known(.failing(count: 1)),
                reviewDecision: .known(.approved),
                hasUnresolvedReviewThreads: .known(false)
            )
        )
        let nextIssue = makeTask(number: 101, title: "Next issue", now: now)

        let syncClient = StubGitHubSyncClient(
            workHandler: { _, _ in WorkspaceWorkBatch(authoredPRs: [pr], assignedIssues: [nextIssue]) },
            focusedDetailsHandler: { _, _, _ in
                FocusedPRDetails(
                    headRefName: "fix/race",
                    baseRefName: "main",
                    failingChecks: [CheckRunDetail(name: "swift-test", status: "completed", conclusion: "failure")],
                    body: "PR body markdown"
                )
            },
            recentCommentsHandler: { _, _, _ in
                [
                    TaskCommentSummary(
                        id: 1, authorLogin: "octocat", isAuthorBot: false, body: "Looks good", updatedAt: now)
                ]
            }
        )

        let cache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.enrich.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cache,
            validatorStore: cache,
            userStateStore: userDB,
            preferencesStore: prefs,
            now: { now }
        )

        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()

        // Wait briefly for the detached lazy enrichment task to publish focusedDetail.
        var enriched: FocusedTaskDetailCore?
        for _ in 0..<40 {
            if let detail = await coordinator.currentState().focusedDetail {
                enriched = detail
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        let detail = try #require(enriched)
        #expect(detail.taskID == pr.canonicalID)
        #expect(detail.headRefName == "fix/race")
        #expect(detail.baseRefName == "main")
        #expect(detail.failingCheckNames == ["swift-test"])
        #expect(detail.latestCommentAuthor == "octocat")
        #expect(detail.bodyMarkdown == "PR body markdown")
        // The whole card comes from one focused query.
        #expect(await syncClient.focusedTaskCallCount == 1)

        // Skipping PR #418 moves focus to Issue #101 and clears the PR's focusedDetail.
        await coordinator.skipFocusedTask()
        #expect(await coordinator.currentState().focusedDetail == nil)

        await prefs.resetToDefaults()
    }

    @Test(
        "Focused enrichment populates author and distinct initiator avatars, and suppresses self/duplicate initiators")
    func focusedEnrichmentPopulatesAuthorAndInitiatorAvatars() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let scope = WorkspaceScope.organization(login: "acme-org")
        let aliceAvatar = URL(string: "https://avatars.githubusercontent.com/u/10?s=64")!
        let bobAvatar = URL(string: "https://avatars.githubusercontent.com/u/20?s=64")!
        let aliceBytes = Data([1, 2, 3])
        let bobBytes = Data([4, 5, 6])

        let pr = TaskItem(
            canonicalID: TaskCanonicalID("pr:acme-org/api#501"),
            repoOwner: "acme-org",
            repoName: "api",
            kind: .pullRequest,
            number: 501,
            title: "Add feature",
            url: URL(string: "https://github.com/acme-org/api/pull/501")!,
            authorLogin: "alice",
            authorAvatarURL: aliceAvatar,
            sources: [.reviewRequestedDirectly],
            updatedAt: now
        )
        let mentionedIssue = TaskItem(
            canonicalID: TaskCanonicalID("issue:acme-org/api#502"),
            repoOwner: "acme-org",
            repoName: "api",
            kind: .issue,
            number: 502,
            title: "Question",
            url: URL(string: "https://github.com/acme-org/api/issues/502")!,
            authorLogin: "alice",
            authorAvatarURL: aliceAvatar,
            sources: [.directMention],
            updatedAt: now.addingTimeInterval(-60)
        )

        let syncClient = StubGitHubSyncClient(
            workHandler: { _, _ in
                WorkspaceWorkBatch(reviewRequestedPRs: [pr], mentionedItems: [mentionedIssue])
            },
            focusedActorsHandler: { task, _ in
                if task.number == 501 {
                    return FocusedTaskActors(
                        author: TaskActor(login: "alice", avatarURL: aliceAvatar),
                        initiator: TaskInitiator(
                            role: .reviewRequested,
                            actor: TaskActor(login: "bob", avatarURL: bobAvatar)
                        )
                    )
                }
                return FocusedTaskActors(
                    author: TaskActor(login: "alice", avatarURL: aliceAvatar),
                    initiator: nil
                )
            },
            avatarDataHandler: { url in
                url == aliceAvatar ? aliceBytes : bobBytes
            },
            recentCommentsHandler: { _, _, number in
                guard number == 502 else { return [] }
                return [
                    TaskCommentSummary(
                        id: 9,
                        authorLogin: "bob",
                        authorAvatarURL: bobAvatar,
                        body: "Hey @abraham can you take a look?",
                        updatedAt: now
                    )
                ]
            }
        )

        let cache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.actors.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cache,
            validatorStore: cache,
            userStateStore: userDB,
            preferencesStore: prefs,
            now: { now }
        )

        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()

        var prDetail: FocusedTaskDetailCore?
        for _ in 0..<40 {
            if let detail = await coordinator.currentState().focusedDetail, detail.taskID == pr.canonicalID {
                prDetail = detail
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        let resolvedPR = try #require(prDetail)
        #expect(resolvedPR.authorLogin == "alice")
        #expect(resolvedPR.authorAvatarData == aliceBytes)
        #expect(resolvedPR.initiatorRole == .reviewRequested)
        #expect(resolvedPR.initiatorLogin == "bob")
        #expect(resolvedPR.initiatorAvatarData == bobBytes)

        // Skipping PR #501 enriches mentioned Issue #502 and resolves @bob from the mentioning comment.
        await coordinator.skipFocusedTask()
        var issueDetail: FocusedTaskDetailCore?
        for _ in 0..<40 {
            if let detail = await coordinator.currentState().focusedDetail, detail.taskID == mentionedIssue.canonicalID
            {
                issueDetail = detail
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let resolvedIssue = try #require(issueDetail)
        #expect(resolvedIssue.authorLogin == "alice")
        #expect(resolvedIssue.initiatorRole == .mentioned)
        #expect(resolvedIssue.initiatorLogin == "bob")
        #expect(resolvedIssue.initiatorAvatarData == bobBytes)

        await prefs.resetToDefaults()
    }

    @Test(
        "hasActiveCopilotSession tracks pre-filter standalone queued/in-progress Copilot sessions and snoozed tasks, and resets on completion or workspace switch"
    )
    func hasActiveCopilotSessionTracksPreFilterSessions() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let personal = WorkspaceScope.personal(ownerLogin: "abraham")
        let org = WorkspaceScope.organization(login: "acme-org")
        let cache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.copilot-poll.\(UUID().uuidString)")
        await prefs.resetToDefaults()
        _ = await prefs.update { $0.autoRefreshSeconds = 60 }

        let standaloneQueued = TaskItem(
            canonicalID: TaskCanonicalID("copilot:solo-1"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .copilotSession,
            number: nil,
            title: "Implement feature",
            url: URL(string: "https://github.com/abraham/right-meow/copilot/tasks/solo-1")!,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.copilotAgentTask(taskID: "solo-1")],
            isOpen: true,
            updatedAt: now,
            copilotState: .queued
        )
        actor CopilotItemsBox {
            var items: [TaskItem] = []
            func set(_ items: [TaskItem]) { self.items = items }
        }
        let copilotBox = CopilotItemsBox()
        await copilotBox.set([standaloneQueued])

        let syncClient = StubGitHubSyncClient(
            copilotHandler: { scope, _ in
                if scope == personal {
                    return .modified(PaginatedItems(items: await copilotBox.items), validator: nil)
                }
                return .modified(PaginatedItems(items: []), validator: nil)
            }
        )

        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cache,
            validatorStore: cache,
            userStateStore: userDB,
            preferencesStore: prefs,
            now: { now }
        )
        let scheduler = SyncScheduler(
            preferencesStore: prefs,
            onBackgroundRefresh: {},
            onSnoozeWake: {},
            hasActiveCopilotSession: { await coordinator.hasActiveCopilotSession() },
            now: { now }
        )

        await coordinator.selectWorkspace(personal, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()

        // Stage 3 drops standalone queued Copilot sessions from rankedTasks, yet fast polling must stay active.
        if case .success(let queue, _) = await coordinator.currentState().loadState {
            #expect(queue.rankedTasks.isEmpty)
        } else {
            Issue.record("Expected .success state")
        }
        #expect(await coordinator.hasActiveCopilotSession() == true)
        let activePlan = await scheduler.nextTickPlan()
        #expect(activePlan.delaySeconds == 15)
        #expect(activePlan.isSnoozeWakeOnly == false)

        // Switching to a workspace with no active Copilot sessions clears the fast-poll flag.
        await coordinator.selectWorkspace(org, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()
        #expect(await coordinator.hasActiveCopilotSession() == false)
        #expect(await scheduler.nextTickPlan().delaySeconds == 60)

        // Switching back to Personal with a snoozed PR whose Copilot session is inProgress still keeps fast polling on.
        // Copilot state arrives from `/agents/tasks` (linked to the PR), never from work searches.
        let snoozedPR = makeTask(
            number: 99,
            title: "Snoozed PR with active Copilot",
            sources: [.authoredPR],
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .known(.clean),
                checksState: .known(.pending),
                reviewDecision: .unknown(reason: "none"),
                hasUnresolvedReviewThreads: .known(false)
            ),
            now: now
        )
        func linkedCopilotSession(_ state: CopilotSessionState, updatedAt: Date) -> TaskItem {
            TaskItem(
                canonicalID: TaskCanonicalID("copilot:t-99"),
                repoOwner: "abraham",
                repoName: "right-meow",
                kind: .copilotSession,
                title: "Copilot session",
                url: URL(string: "https://github.com/abraham/right-meow/copilot/tasks/t-99")!,
                authorLogin: "copilot-swe-agent[bot]",
                isAuthorBot: true,
                sources: [.copilotAgentTask(taskID: "t-99")],
                updatedAt: updatedAt,
                copilotState: state,
                linkedPRNumber: 99
            )
        }
        try await userDB.snooze(
            canonicalID: snoozedPR.canonicalID,
            scope: personal,
            title: snoozedPR.title,
            until: now.addingTimeInterval(3_600),
            now: now
        )
        await syncClient.setWorkHandler { _, _ in WorkspaceWorkBatch(authoredPRs: [snoozedPR]) }
        await copilotBox.set([linkedCopilotSession(.inProgress, updatedAt: now)])
        await coordinator.selectWorkspace(personal, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()
        if case .success(let queue, _) = await coordinator.currentState().loadState {
            #expect(queue.rankedTasks.isEmpty)
        }
        #expect(await coordinator.hasActiveCopilotSession() == true)

        // Once Copilot finishes (waitingForUser), fast polling turns off.
        await copilotBox.set([linkedCopilotSession(.waitingForUser, updatedAt: now.addingTimeInterval(60))])
        await coordinator.refresh(trigger: .manual)
        await coordinator.waitForActiveSync()
        #expect(await coordinator.hasActiveCopilotSession() == false)

        await prefs.resetToDefaults()
    }

    @Test(
        "WorkspaceCoordinator wires recently expired snooze wake bumps and records shownAsTop and skipped diagnostics with primarySignalID"
    )
    func snoozeWakeBumpAndRankingDiagnosticsEndToEnd() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = TestClock(start)
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let cache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.diag.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        // Issue #1 has a security label (+25) over subscribed notification (+15), so reasons.first is the modifier
        // while primarySignalID is "notif.unread.subscribed". Issue #2 is a plain assigned issue (+50).
        let securityNotif = TaskItem(
            canonicalID: TaskCanonicalID("issue:abraham/right-meow#1"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .issue,
            number: 1,
            title: "Security thread",
            url: URL(string: "https://github.com/abraham/right-meow/issues/1")!,
            authorLogin: "sara",
            sources: [.unreadNotification(reason: .subscribed)],
            updatedAt: start,
            lastHumanActivityAt: start,
            workflow: WorkflowMetadata(labels: ["security"]),
            notificationThreadID: "t-1"
        )
        let assignedIssue = makeTask(number: 2, title: "Assigned issue", sources: [.assignedIssue], now: start)

        let syncClient = StubGitHubSyncClient(
            workHandler: { _, _ in WorkspaceWorkBatch(assignedIssues: [assignedIssue]) },
            notificationsHandler: { _ in .modified(PaginatedItems(items: [securityNotif]), validator: nil) }
        )
        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cache,
            validatorStore: cache,
            userStateStore: userDB,
            preferencesStore: prefs,
            now: { clock.now() }
        )

        // Snooze #1 until start + 60s.
        try await userDB.snooze(
            canonicalID: securityNotif.canonicalID,
            scope: scope,
            title: securityNotif.title,
            until: start.addingTimeInterval(60),
            now: start
        )

        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()

        // While #1 is snoozed, #2 is top; passive refresh keeping #2 top must not double-count shownAsTop.
        await coordinator.refresh(trigger: .background)
        await coordinator.waitForActiveSync()
        var diagnostics = Dictionary(
            uniqueKeysWithValues: try await userDB.rankingDiagnostics().map { ($0.signalID, $0) })
        #expect(diagnostics["issue.assigned"]?.shownAsTop == 1)

        // Advance past snooze expiry (+120s, within 2h wake window): #1 wakes with +15 mod.snooze_woke
        // (15 + 25 + 15 + freshness = 70 > assignedIssue's 50 + 15 = 65) and takes #1!
        clock.advance(by: 120)
        await coordinator.rerankLocally(trigger: .postAction)
        if case .success(let queue, _) = await coordinator.currentState().loadState {
            let top = try #require(queue.focusedTask)
            #expect(top.id == securityNotif.canonicalID)
            #expect(top.components.first { $0.signalID == .modSnoozeWoke }?.delta == 15)
        } else {
            Issue.record("Expected .success after snooze wake")
        }

        // Skipping #1 records .skipped under its true primarySignalID ("notif.unread.subscribed"), not the security modifier.
        await coordinator.skipFocusedTask()
        diagnostics = Dictionary(uniqueKeysWithValues: try await userDB.rankingDiagnostics().map { ($0.signalID, $0) })
        #expect(diagnostics["notif.unread.subscribed"]?.shownAsTop == 1)
        #expect(diagnostics["notif.unread.subscribed"]?.skippedCount == 1)
        #expect(diagnostics["mod.security_or_bounty"] == nil)

        await prefs.resetToDefaults()
    }

    @Test(
        "WorkspaceCoordinator enforces source_sync_state next_retry_at on non-manual syncs, backs off repeated failures, and clears state on recovery"
    )
    func workspaceEnforcesNextRetryAtAndExponentialBackoff() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = TestClock(start)
        let scope = WorkspaceScope.organization(login: "acme-org")
        let cache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.backoff.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        actor ModeBox {
            var failAll = true
            var rateLimitNotificationsUntil: Date?
            func setFailAll(_ value: Bool) { failAll = value }
            func setRateLimitNotifications(_ until: Date?) { rateLimitNotificationsUntil = until }
        }
        let mode = ModeBox()
        let healthyIssue = makeTask(owner: "acme-org", repo: "api", number: 55, title: "Healthy", now: start)

        let syncClient = StubGitHubSyncClient(
            workHandler: { _, _ in
                if await mode.failAll {
                    throw GitHubAPIError.serverError(statusCode: 503, message: "Service Unavailable")
                }
                return WorkspaceWorkBatch(assignedIssues: [healthyIssue])
            },
            notificationsHandler: { _ in
                if let until = await mode.rateLimitNotificationsUntil {
                    throw GitHubAPIError.rateLimited(resource: "core", resetAt: until, isSecondary: false)
                }
                if await mode.failAll {
                    throw GitHubAPIError.serverError(statusCode: 503, message: "Service Unavailable")
                }
                return .modified(PaginatedItems(items: []), validator: nil)
            },
            copilotHandler: { _, _ in
                if await mode.failAll {
                    throw GitHubAPIError.serverError(statusCode: 503, message: "Service Unavailable")
                }
                return .modified(PaginatedItems(items: []), validator: nil)
            }
        )

        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cache,
            validatorStore: cache,
            userStateStore: userDB,
            preferencesStore: prefs,
            now: { clock.now() }
        )

        // 1. First sync fails all 3 sources with 503 -> 30s per-source backoff, consecutiveSyncFailures == 1.
        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()
        #expect(await syncClient.workCallCount == 1)
        #expect(await syncClient.notificationsCallCount == 1)
        #expect(await syncClient.copilotCallCount == 1)
        #expect(await coordinator.consecutiveSyncFailuresCount() == 1)
        #expect(await coordinator.nextEligibleBackgroundRefreshDate() == start.addingTimeInterval(30))

        // 2. Background refresh 10s later skips all 3 sources while in cooldown.
        clock.advance(by: 10)
        await coordinator.refresh(trigger: .background)
        await coordinator.waitForActiveSync()
        #expect(await syncClient.workCallCount == 1)
        #expect(await syncClient.notificationsCallCount == 1)
        #expect(await syncClient.copilotCallCount == 1)

        // 3. After 30s total, second failure doubles per-source backoff to 60s and increments streak to 2.
        clock.advance(by: 20)
        await coordinator.refresh(trigger: .background)
        await coordinator.waitForActiveSync()
        #expect(await syncClient.workCallCount == 2)
        #expect(await coordinator.consecutiveSyncFailuresCount() == 2)
        #expect(await coordinator.nextEligibleBackgroundRefreshDate() == clock.now().addingTimeInterval(60))

        // 4. Manual refresh bypasses next_retry_at; when GraphQL & Copilot recover while notifications is rate-limited,
        //    streak resets to 0, GraphQL failure warning clears, and notifications gets its resetAt cooldown.
        let notifReset = clock.now().addingTimeInterval(600)
        await mode.setFailAll(false)
        await mode.setRateLimitNotifications(notifReset)
        await coordinator.refresh(trigger: .manual)
        await coordinator.waitForActiveSync()
        #expect(await syncClient.workCallCount == 3)
        #expect(await syncClient.notificationsCallCount == 3)
        #expect(await coordinator.consecutiveSyncFailuresCount() == 0)
        #expect(await coordinator.nextEligibleBackgroundRefreshDate() == nil)
        if case .success(let queue, let meta) = await coordinator.currentState().loadState {
            #expect(queue.focusedTask?.item.number == 55)
            #expect(meta.partialWarnings.contains { $0.source == SourceKind.graphQLWork.rawValue } == false)
            #expect(meta.partialWarnings.contains { $0.source == SourceKind.notifications.rawValue } == true)
        } else {
            Issue.record("Expected .success after partial recovery")
        }

        // 5. Background refresh while notifications is rate-limited skips notifications but syncs GraphQL.
        clock.advance(by: 100)
        await coordinator.refresh(trigger: .background)
        await coordinator.waitForActiveSync()
        #expect(await syncClient.workCallCount == 4)
        #expect(await syncClient.notificationsCallCount == 3)

        // 6. Advancing past notifReset allows notifications to recover.
        await mode.setRateLimitNotifications(nil)
        clock.advance(by: 500)
        await coordinator.refresh(trigger: .background)
        await coordinator.waitForActiveSync()
        #expect(await syncClient.notificationsCallCount == 4)

        await prefs.resetToDefaults()
    }

    @Test("SyncScheduler runs volatile-only refreshes between full syncs without pushing the full sync back")
    func schedulerVolatileRefreshTicks() async {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = TestClock(start)
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.sched-vol.\(UUID().uuidString)")
        await prefs.resetToDefaults()
        _ = await prefs.update { $0.autoRefreshSeconds = 300 }

        actor Signals {
            var failures = 0
            var volatileDue: Date?
            /// The background loop parks in a long sleep; manual ticks advance the test clock instead.
            var isManualTick = false
            func set(failures: Int = 0, volatileDue: Date?) {
                self.failures = failures
                self.volatileDue = volatileDue
            }
            func setManualTick() { isManualTick = true }
        }
        let signals = Signals()
        let fullCount = CallCounter()
        let volatileCount = CallCounter()
        let scheduler = SyncScheduler(
            preferencesStore: prefs,
            onBackgroundRefresh: { await fullCount.increment() },
            onSnoozeWake: {},
            consecutiveSyncFailures: { await signals.failures },
            nextVolatileRefreshDate: { await signals.volatileDue },
            onVolatileRefresh: { await volatileCount.increment() },
            sleep: { seconds in
                if await signals.isManualTick {
                    clock.advance(by: seconds)
                } else {
                    try await Task.sleep(for: .seconds(3600))
                }
            },
            now: { clock.now() }
        )
        await scheduler.setAuthenticated(true)

        // Due well before the 300 s sync: a volatile tick. Due within 15 s of it: the full sync covers it.
        await signals.set(volatileDue: start.addingTimeInterval(60))
        #expect(await scheduler.nextTickPlan() == SyncTickPlan(delaySeconds: 60, action: .volatileRefresh))
        await signals.set(volatileDue: start.addingTimeInterval(290))
        #expect(await scheduler.nextTickPlan() == SyncTickPlan(delaySeconds: 300, action: .fullSync))

        // While backing off after failures, only the (backed-off) full sync runs.
        await signals.set(failures: 1, volatileDue: start.addingTimeInterval(60))
        #expect(await scheduler.nextTickPlan() == SyncTickPlan(delaySeconds: 600, action: .fullSync))

        // Run the volatile tick at +60 s.
        await signals.setManualTick()
        await signals.set(volatileDue: start.addingTimeInterval(60))
        await scheduler.runSingleTick()
        #expect(await volatileCount.count == 1)
        #expect(await fullCount.count == 0)

        // Something still due right away waits out the 30 s gap, and the full sync stays at +300 s (240 s left).
        await signals.set(volatileDue: clock.now())
        #expect(await scheduler.nextTickPlan() == SyncTickPlan(delaySeconds: 30, action: .volatileRefresh))
        await scheduler.runSingleTick()
        await signals.set(volatileDue: nil)
        #expect(await scheduler.nextTickPlan() == SyncTickPlan(delaySeconds: 210, action: .fullSync))
        await scheduler.runSingleTick()
        #expect(await fullCount.count == 1)
        #expect(await volatileCount.count == 2)
        #expect(clock.now() == start.addingTimeInterval(300))

        // After a full sync the interval restarts.
        #expect(await scheduler.nextTickPlan() == SyncTickPlan(delaySeconds: 300, action: .fullSync))

        await scheduler.stop()
        await prefs.resetToDefaults()
    }

    @Test(
        "SyncScheduler backs off exponentially on repeated failures, respects nextEligibleRefreshDate, and still wakes local snoozes on time"
    )
    func schedulerExponentialBackoffAndCooldownRespect() async {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = TestClock(start)
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.sched-bo.\(UUID().uuidString)")
        await prefs.resetToDefaults()
        _ = await prefs.update { $0.autoRefreshSeconds = 60 }

        actor SchedulerSignals {
            var failures = 0
            var eligibleAt: Date?
            var snoozeAt: Date?
            func set(failures: Int, eligibleAt: Date?, snoozeAt: Date?) {
                self.failures = failures
                self.eligibleAt = eligibleAt
                self.snoozeAt = snoozeAt
            }
        }
        let signals = SchedulerSignals()
        let refreshCount = CallCounter()

        let scheduler = SyncScheduler(
            preferencesStore: prefs,
            onBackgroundRefresh: { await refreshCount.increment() },
            onSnoozeWake: {},
            earliestSnoozeWakeDate: { await signals.snoozeAt },
            nextEligibleRefreshDate: { await signals.eligibleAt },
            consecutiveSyncFailures: { await signals.failures },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            now: { clock.now() }
        )
        await scheduler.setAuthenticated(true)

        // 1 failure -> 60 * 2 = 120s; 2 failures -> 240s; 5 failures -> capped at 900s.
        await signals.set(failures: 1, eligibleAt: nil, snoozeAt: nil)
        #expect(await scheduler.nextTickPlan().delaySeconds == 120)
        await signals.set(failures: 2, eligibleAt: nil, snoozeAt: nil)
        #expect(await scheduler.nextTickPlan().delaySeconds == 240)
        await signals.set(failures: 5, eligibleAt: nil, snoozeAt: nil)
        #expect(await scheduler.nextTickPlan().delaySeconds == 900)

        // Explicit rate-limit eligibleAt further out (1200s) wins over backoff cap, yet local snooze (45s) wakes on time.
        let rateLimitUntil = start.addingTimeInterval(1200)
        await signals.set(failures: 1, eligibleAt: rateLimitUntil, snoozeAt: start.addingTimeInterval(45))
        let snoozePlan = await scheduler.nextTickPlan()
        #expect(snoozePlan.isSnoozeWakeOnly == true)
        #expect(snoozePlan.delaySeconds == 45)

        await signals.set(failures: 1, eligibleAt: rateLimitUntil, snoozeAt: nil)
        let cooldownPlan = await scheduler.nextTickPlan()
        #expect(cooldownPlan.isSnoozeWakeOnly == false)
        #expect(cooldownPlan.delaySeconds == 1200)

        // Foreground activation during active cooldown must not fire a background refresh.
        await scheduler.handleLifecycle(.didBecomeActive)
        #expect(await refreshCount.count == 0)

        // Advancing past cooldown allows foreground activation to refresh.
        clock.advance(by: 1200)
        await scheduler.handleLifecycle(.didBecomeActive)
        #expect(await refreshCount.count == 1)

        await scheduler.stop()
        await prefs.resetToDefaults()
    }

    @Test(
        "Sticky GraphQL warnings clear on clean recovery, clear .graphQLWork on partial recovery, and supersede .graphQLPartial on full failure"
    )
    func graphQLWarningsClearAndSupersedeCleanly() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = TestClock(start)
        let scope = WorkspaceScope.organization(login: "acme-org")
        let cache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.gql-warn.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        let issue = makeTask(owner: "acme-org", repo: "api", number: 77, title: "Tracked issue", now: start)

        enum WorkOutcome {
            case clean
            case partial
            case fullFailure
        }
        actor ModeBox {
            var outcome: WorkOutcome = .fullFailure
            func set(_ next: WorkOutcome) { outcome = next }
        }
        let mode = ModeBox()

        let syncClient = StubGitHubSyncClient(
            workHandler: { _, _ in
                switch await mode.outcome {
                case .clean:
                    return WorkspaceWorkBatch(assignedIssues: [issue])
                case .partial:
                    return WorkspaceWorkBatch(
                        assignedIssues: [issue],
                        isTruncatedBySource: [.mention: true],
                        partialErrors: [.serverError(statusCode: 502, message: "Bad Gateway")]
                    )
                case .fullFailure:
                    throw GitHubAPIError.serverError(statusCode: 503, message: "Service Unavailable")
                }
            }
        )

        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cache,
            validatorStore: cache,
            userStateStore: userDB,
            preferencesStore: prefs,
            now: { clock.now() }
        )

        // 1. Full GraphQL failure records .graphQLWork warning (while healthy notifications/copilot keep .success).
        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()
        if case .success(_, let meta) = await coordinator.currentState().loadState {
            #expect(meta.partialWarnings.map(\.source) == [SourceKind.graphQLWork.rawValue])
        } else {
            Issue.record("Expected degraded .success with .graphQLWork warning")
        }

        // 2. Partial GraphQL recovery clears .graphQLWork and shows only .graphQLPartial.
        await mode.set(.partial)
        clock.advance(by: 60)
        await coordinator.refresh(trigger: .manual)
        await coordinator.waitForActiveSync()
        if case .success(_, let meta) = await coordinator.currentState().loadState {
            #expect(meta.partialWarnings.map(\.source) == [SourceKind.graphQLPartial.rawValue])
        } else {
            Issue.record("Expected degraded .success with only .graphQLPartial warning")
        }

        // 3. Full GraphQL failure supersedes .graphQLPartial so only .graphQLWork is shown.
        await mode.set(.fullFailure)
        clock.advance(by: 60)
        await coordinator.refresh(trigger: .manual)
        await coordinator.waitForActiveSync()
        if case .success(_, let meta) = await coordinator.currentState().loadState {
            #expect(meta.partialWarnings.map(\.source) == [SourceKind.graphQLWork.rawValue])
        } else {
            Issue.record("Expected degraded .success with only .graphQLWork warning")
        }

        // 4. Clean GraphQL sync clears both .graphQLWork and .graphQLPartial warnings completely.
        await mode.set(.clean)
        clock.advance(by: 60)
        await coordinator.refresh(trigger: .manual)
        await coordinator.waitForActiveSync()
        if case .success(_, let meta) = await coordinator.currentState().loadState {
            #expect(meta.partialWarnings.isEmpty)
        } else {
            Issue.record("Expected healthy .success with zero warnings")
        }

        // 5. Partial warning followed directly by clean sync also clears .graphQLPartial.
        await mode.set(.partial)
        clock.advance(by: 60)
        await coordinator.refresh(trigger: .manual)
        await coordinator.waitForActiveSync()
        if case .success(_, let meta) = await coordinator.currentState().loadState {
            #expect(meta.partialWarnings.map(\.source) == [SourceKind.graphQLPartial.rawValue])
        }
        await mode.set(.clean)
        clock.advance(by: 60)
        await coordinator.refresh(trigger: .manual)
        await coordinator.waitForActiveSync()
        if case .success(_, let meta) = await coordinator.currentState().loadState {
            #expect(meta.partialWarnings.isEmpty)
        } else {
            Issue.record("Expected healthy .success with zero warnings after partial recovery")
        }

        await prefs.resetToDefaults()
    }

    @Test(
        "SAML SSO partial warnings persist authorizationURL, update workspace.ssoStatus, clear on recovery, and non-SSO fatal errors use localizedDescription"
    )
    func ssoStatusAndPartialActionURLAndLocalizedFatalError() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = TestClock(start)
        let orgScope = WorkspaceScope.organization(login: "corp")
        let ssoURL = URL(string: "https://github.com/orgs/corp/sso?authorization_request=xyz")!
        let cache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.sso-ux.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        let initialWorkspaces = [
            WorkspaceSummary(scope: .personal(ownerLogin: "abraham")),
            WorkspaceSummary(scope: orgScope, displayName: "corp", ssoStatus: .ok),
        ]
        try await cache.saveWorkspaces(initialWorkspaces, syncedAt: start)

        let issue = makeTask(owner: "corp", repo: "api", number: 12, title: "Visible issue", now: start)

        actor ModeBox {
            var ssoPartial = true
            var fatalNetwork = false
            func set(ssoPartial: Bool, fatalNetwork: Bool) {
                self.ssoPartial = ssoPartial
                self.fatalNetwork = fatalNetwork
            }
        }
        let mode = ModeBox()

        let syncClient = StubGitHubSyncClient(
            workHandler: { _, _ in
                if await mode.fatalNetwork {
                    throw GitHubAPIError.network(code: -1009, message: "The Internet connection appears to be offline.")
                }
                if await mode.ssoPartial {
                    return WorkspaceWorkBatch(
                        assignedIssues: [issue],
                        partialErrors: [.ssoRequired(organization: nil, authorizationURL: ssoURL)]
                    )
                }
                return WorkspaceWorkBatch(assignedIssues: [issue])
            },
            notificationsHandler: { _ in
                if await mode.fatalNetwork {
                    throw GitHubAPIError.network(code: -1009, message: "The Internet connection appears to be offline.")
                }
                return .modified(PaginatedItems(items: []), validator: nil)
            },
            copilotHandler: { _, _ in
                if await mode.fatalNetwork {
                    throw GitHubAPIError.network(code: -1009, message: "The Internet connection appears to be offline.")
                }
                return .modified(PaginatedItems(items: []), validator: nil)
            }
        )

        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cache,
            validatorStore: cache,
            userStateStore: userDB,
            preferencesStore: prefs,
            now: { clock.now() }
        )

        // 1. SSO partial failure carries authorizationURL on PartialWarning, resolves org from scope, and sets ssoStatus.
        await coordinator.selectWorkspace(orgScope, currentUserLogin: "abraham", workspaces: initialWorkspaces)
        await coordinator.waitForActiveSync()
        let ssoState = await coordinator.currentState()
        #expect(ssoState.workspaces.first { $0.scope == orgScope }?.ssoStatus == .ssoRequired)
        #expect(try await cache.loadWorkspaces().first { $0.scope == orgScope }?.ssoStatus == .ssoRequired)
        if case .success(_, let meta) = ssoState.loadState {
            let warning = try #require(meta.partialWarnings.first { $0.source == SourceKind.graphQLPartial.rawValue })
            #expect(warning.message.contains("corp"))
            #expect(warning.actionURL == ssoURL)
        } else {
            Issue.record("Expected degraded .success with SSO partial warning")
        }

        // 2. After SSO is authorized and sync succeeds cleanly, ssoStatus resets to .ok and warning clears.
        await mode.set(ssoPartial: false, fatalNetwork: false)
        clock.advance(by: 60)
        await coordinator.refresh(trigger: .manual)
        await coordinator.waitForActiveSync()
        let recoveredState = await coordinator.currentState()
        #expect(recoveredState.workspaces.first { $0.scope == orgScope }?.ssoStatus == .ok)
        #expect(try await cache.loadWorkspaces().first { $0.scope == orgScope }?.ssoStatus == .ok)
        if case .success(_, let meta) = recoveredState.loadState {
            #expect(meta.partialWarnings.isEmpty)
        } else {
            Issue.record("Expected healthy .success after SSO recovery")
        }

        // 3. Cold fatal non-SSO failure uses error.localizedDescription (not raw Swift enum syntax).
        try await cache.purgeAllCachedData()
        await mode.set(ssoPartial: false, fatalNetwork: true)
        await coordinator.selectWorkspace(orgScope, currentUserLogin: "abraham", workspaces: initialWorkspaces)
        await coordinator.waitForActiveSync()
        if case .failure(let display, _, _) = await coordinator.currentState().loadState {
            #expect(display.message == "The Internet connection appears to be offline.")
            #expect(!display.message.contains("network(code:"))
        } else {
            Issue.record("Expected cold fatal .failure with localizedDescription")
        }

        await prefs.resetToDefaults()
    }
}
