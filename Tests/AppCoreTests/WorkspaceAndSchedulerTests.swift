import Foundation
import Testing
import Domain
import GitHubAPI
import Storage
import AppCore

private actor ControllableSyncClient: GitHubSyncProviding {
    var workHandler: @Sendable (WorkspaceScope, String) async throws -> WorkspaceWorkBatch
    var notificationsHandler: @Sendable (HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>>
    var copilotHandler: @Sendable (WorkspaceScope, HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>>
    var focusedDetailsHandler: @Sendable (String, String, Int) async throws -> FocusedPRDetails
    private(set) var workCallCount = 0
    private(set) var notificationsCallCount = 0
    private(set) var copilotCallCount = 0

    init(
        workHandler: @escaping @Sendable (WorkspaceScope, String) async throws -> WorkspaceWorkBatch = { _, _ in WorkspaceWorkBatch() },
        notificationsHandler: @escaping @Sendable (HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> = { _ in
            .modified(PaginatedItems(items: []), validator: nil)
        },
        copilotHandler: @escaping @Sendable (WorkspaceScope, HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> = { _, _ in
            .modified(PaginatedItems(items: []), validator: nil)
        },
        focusedDetailsHandler: @escaping @Sendable (String, String, Int) async throws -> FocusedPRDetails = { _, _, _ in FocusedPRDetails() }
    ) {
        self.workHandler = workHandler
        self.notificationsHandler = notificationsHandler
        self.copilotHandler = copilotHandler
        self.focusedDetailsHandler = focusedDetailsHandler
    }

    func setWorkHandler(_ handler: @escaping @Sendable (WorkspaceScope, String) async throws -> WorkspaceWorkBatch) {
        self.workHandler = handler
    }

    func fetchWorkspaceWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkspaceWorkBatch {
        workCallCount += 1
        return try await workHandler(scope, currentUserLogin)
    }

    func fetchNotifications(validator: HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> {
        notificationsCallCount += 1
        return try await notificationsHandler(validator)
    }

    func fetchCopilotTasks(scope: WorkspaceScope, validator: HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> {
        copilotCallCount += 1
        return try await copilotHandler(scope, validator)
    }

    func fetchFocusedPRDetails(owner: String, repo: String, number: Int, headSHA: String?) async throws -> FocusedPRDetails {
        try await focusedDetailsHandler(owner, repo, number)
    }

    func fetchRecentComments(owner: String, repo: String, number: Int) async throws -> [TaskCommentSummary] {
        []
    }

    func fetchRepoCopilotCapability(owner: String, repo: String) async throws -> RepoCapability {
        RepoCapability(repoFullName: "\(owner)/\(repo)".lowercased(), copilotAvailable: false)
    }

    func fetchWorkspaceRepositories(scope: WorkspaceScope, validator: HTTPValidator?) async throws -> ConditionalResponse<[RepositorySummary]> {
        .modified([], validator: nil)
    }

    func fetchRepoBranches(owner: String, repo: String, validator: HTTPValidator?) async throws -> ConditionalResponse<[String]> {
        .modified([], validator: nil)
    }
}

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

private actor MutableClock {
    private var current: Date
    init(_ start: Date) { self.current = start }
    func now() -> Date { current }
    func advance(by seconds: TimeInterval) { current = current.addingTimeInterval(seconds) }
}

private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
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
            canonicalID: TaskCanonicalID("\(isPR ? "pr" : "issue"):\(owner.lowercased())/\(repo.lowercased())#\(number)"),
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

    @Test("SWR immediately renders cached task with isRefreshing=true before live network completes, then prunes ghosts")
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
            syncMeta: SourceSyncMetadata(attemptedAt: now.addingTimeInterval(-300), succeededAt: now.addingTimeInterval(-300))
        )

        let gate = Gate()
        let freshNew = makeTask(number: 42, title: "Brand new issue", now: now)
        let syncClient = ControllableSyncClient(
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

    @Test("Rate-limited notifications and 404 Copilot tasks surface visible partial warnings while healthy GraphQL work renders")
    func partialWarningsDegradeGracefully() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let scope = WorkspaceScope.organization(login: "acme-org")
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.partial.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        let issue = makeTask(owner: "acme-org", repo: "api", number: 700, title: "Healthy GraphQL issue", now: now)
        let syncClient = ControllableSyncClient(
            workHandler: { _, _ in WorkspaceWorkBatch(assignedIssues: [issue]) },
            notificationsHandler: { _ in
                throw GitHubAPIError.rateLimited(resource: "core", resetAt: now.addingTimeInterval(600), isSecondary: false)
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
            #expect(meta.partialWarnings.contains { $0.source == "notifications" && $0.message.contains("rate-limited") })
            #expect(meta.partialWarnings.contains { $0.source == "copilot_tasks" })
        } else {
            Issue.record("Expected degraded .success with partial warnings, got \(finalState.loadState)")
        }

        await prefs.resetToDefaults()
    }

    @Test("304 Not Modified advances each conditional source's next poll by its own interval, so background refreshes skip both")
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

        let syncClient = ControllableSyncClient(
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
        #expect(notifications.nextEligibleAt == now.addingTimeInterval(60)) // X-Poll-Interval floor of 60s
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
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.copilot-decode.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        actor ActivityCollector {
            private(set) var entries: [ActivityEntry] = []
            func append(_ entry: ActivityEntry) { entries.append(entry) }
        }
        let collector = ActivityCollector()

        let issue = makeTask(owner: "abraham", repo: "right-meow", number: 42, title: "Healthy PR", now: now)
        let syncClient = ControllableSyncClient(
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

    @Test("Cold fatal SAML SSO failure across all sources emits .failure with .openSSO retry descriptor")
    func coldFatalSSOFailure() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let ssoURL = URL(string: "https://github.com/orgs/corp/sso?authorization_request=xyz")!
        let scope = WorkspaceScope.organization(login: "corp")
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.sso.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        let syncClient = ControllableSyncClient(
            workHandler: { _, _ in throw GitHubAPIError.ssoRequired(organization: "corp", authorizationURL: ssoURL) },
            notificationsHandler: { _ in throw GitHubAPIError.ssoRequired(organization: "corp", authorizationURL: ssoURL) },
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

        let syncClient = ControllableSyncClient(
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
        let clock = MutableClock(start)
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.sched.\(UUID().uuidString)")
        await prefs.resetToDefaults()
        _ = await prefs.update { $0.autoRefreshSeconds = 60 }

        let refreshCounter = Counter()
        let snoozeCounter = Counter()
        let copilotFlag = Counter() // 0 = false, >0 = true

        let scheduler = SyncScheduler(
            preferencesStore: prefs,
            onBackgroundRefresh: { await refreshCounter.increment() },
            onSnoozeWake: { await snoozeCounter.increment() },
            hasActiveCopilotSession: { await copilotFlag.value > 0 },
            earliestSnoozeWakeDate: {
                // Snooze wakes 25s after start.
                start.addingTimeInterval(25)
            },
            sleep: { seconds in
                await clock.advance(by: seconds)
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
        let dateBox = LockedDate(start)
        let debouncedRefreshCount = Counter()
        let debouncedScheduler = SyncScheduler(
            preferencesStore: prefs,
            onBackgroundRefresh: { await debouncedRefreshCount.increment() },
            onSnoozeWake: {},
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            now: { dateBox.get() }
        )
        await debouncedScheduler.setAuthenticated(true)

        await debouncedScheduler.handleLifecycle(.didBecomeActive)
        #expect(await debouncedRefreshCount.value == 1)

        // 5s later -> debounced!
        dateBox.advance(by: 5)
        await debouncedScheduler.handleLifecycle(.didBecomeActive)
        #expect(await debouncedRefreshCount.value == 1)

        // +6s (11s total) -> allowed!
        dateBox.advance(by: 6)
        await debouncedScheduler.handleLifecycle(.didWakeFromSleep)
        #expect(await debouncedRefreshCount.value == 2)

        // Offline -> no refresh on foreground.
        dateBox.advance(by: 20)
        await debouncedScheduler.handleLifecycle(.networkChanged(isOnline: false))
        await debouncedScheduler.handleLifecycle(.didBecomeActive)
        #expect(await debouncedRefreshCount.value == 2)

        // Back online -> immediate debounced refresh fires!
        await debouncedScheduler.handleLifecycle(.networkChanged(isOnline: true))
        #expect(await debouncedRefreshCount.value == 3)

        await debouncedScheduler.stop()
        await scheduler.stop()
        await prefs.resetToDefaults()
        _ = await clock.now()
        _ = await refreshCounter.value
        _ = await snoozeCounter.value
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
        let syncClient = ControllableSyncClient(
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

        let syncClient = ControllableSyncClient(
            workHandler: { _, _ in WorkspaceWorkBatch(authoredPRs: [pr], assignedIssues: [nextIssue]) },
            focusedDetailsHandler: { _, _, _ in
                FocusedPRDetails(
                    headRefName: "fix/race",
                    baseRefName: "main",
                    failingChecks: [CheckRunDetail(name: "swift-test", status: "completed", conclusion: "failure")],
                    recentComments: [
                        TaskCommentSummary(id: 1, authorLogin: "octocat", isAuthorBot: false, body: "Looks good", updatedAt: now),
                    ],
                    body: "PR body markdown"
                )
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

        // Skipping PR #418 moves focus to Issue #101 and clears the PR's focusedDetail.
        await coordinator.skipFocusedTask()
        #expect(await coordinator.currentState().focusedDetail == nil)

        await prefs.resetToDefaults()
    }
}

private final class LockedDate: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ initial: Date) { self.date = initial }

    func get() -> Date {
        lock.withLock { date }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { date = date.addingTimeInterval(seconds) }
    }
}
