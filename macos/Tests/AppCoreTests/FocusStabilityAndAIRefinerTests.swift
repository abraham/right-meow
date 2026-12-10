import AI
import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage
import TestSupport
import Testing

private struct StubAIPipeline: AIPipelineExecuting {
    let rawRefinements: [AIRefinement]

    func execute<Output: Decodable & Sendable>(
        _ request: AIInferenceRequest<Output>
    ) async -> AIExecutionOutcome<Output> {
        let encoded = try! JSONEncoder().encode(rawRefinements)
        let decoded = try! JSONDecoder().decode(Output.self, from: encoded)
        switch request.validateOutput(decoded) {
        case .success(let valid):
            return .succeeded(
                valid,
                metadata: AIExecutionMetadata(
                    tier: request.requestedTier, modelID: "stub-model", durationMilliseconds: 12, wasCached: false)
            )
        case .failure(let err):
            return .rejected(.validationFailed(err.reason))
        }
    }
}

@Suite("Focus Hysteresis & PipelineTaskAIRefiner Tests")
struct FocusStabilityAndAIRefinerTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func makePR(
        number: Int,
        sources: Set<TaskSource>,
        author: String = "abraham",
        mergeable: SignalAvailability<MergeableState> = .known(.clean),
        checks: SignalAvailability<ChecksRollup> = .known(.passing),
        reviewDecision: SignalAvailability<ReviewDecision> = .unknown(reason: "none"),
        updatedOffset: TimeInterval = -600
    ) -> TaskItem {
        TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#\(number)"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: number,
            title: "PR #\(number)",
            url: URL(string: "https://github.com/abraham/right-meow/pull/\(number)")!,
            authorLogin: author,
            sources: sources,
            updatedAt: now.addingTimeInterval(updatedOffset),
            lastHumanActivityAt: now.addingTimeInterval(updatedOffset),
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: mergeable,
                checksState: checks,
                reviewDecision: reviewDecision,
                hasUnresolvedReviewThreads: .known(false)
            )
        )
    }

    @Test(
        "Passive background refresh holds focus within +12 pt hysteresis, promotes immediately on manual refresh or higher critical tier"
    )
    func hysteresisAndCriticalTierPromotion() async throws {
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.hyst.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        // #1: Direct review request (75 + 15 freshness = 90, severity: .high)
        let pr1 = makePR(number: 1, sources: [.reviewRequestedDirectly], author: "sara")
        // #2: Changes requested (80 + 15 freshness = 95, severity: .high -> only +5 pts ahead, < +12 hysteresis!)
        let pr2 = makePR(number: 2, sources: [.authoredPR], reviewDecision: .known(.changesRequested))
        // #3: Failing CI (85 + 15 freshness = 100, severity: .critical -> only +10 pts ahead, BUT higher critical tier!)
        let pr3 = makePR(number: 3, sources: [.authoredPR], checks: .known(.failing(count: 1)))

        let syncClient = StubGitHubSyncClient(workHandler: { _, _ in WorkspaceWorkBatch(reviewRequestedPRs: [pr1]) })
        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            userStateStore: userDB,
            preferencesStore: prefs,
            now: { self.now }
        )

        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()

        // Background refresh adds pr2 (+5 pts, same .high tier) -> hysteresis keeps pr1 focused!
        await syncClient.setWorkBatch(WorkspaceWorkBatch(authoredPRs: [pr2], reviewRequestedPRs: [pr1]))
        await coordinator.refresh(trigger: .background)
        await coordinator.waitForActiveSync()
        if case .success(let queue, _) = await coordinator.currentState().loadState {
            #expect(queue.focusedTask?.item.number == 1)
        } else {
            Issue.record("Expected .success")
        }

        // Manual refresh bypasses hysteresis -> pr2 takes #1!
        await coordinator.refresh(trigger: .manual)
        await coordinator.waitForActiveSync()
        if case .success(let queue, _) = await coordinator.currentState().loadState {
            #expect(queue.focusedTask?.item.number == 2)
        } else {
            Issue.record("Expected .success")
        }

        // Background refresh adds pr3 (+5 pts above pr2, BUT enters .critical tier) -> promotes pr3 immediately!
        await syncClient.setWorkBatch(WorkspaceWorkBatch(authoredPRs: [pr2, pr3], reviewRequestedPRs: [pr1]))
        await coordinator.refresh(trigger: .background)
        await coordinator.waitForActiveSync()
        if case .success(let queue, _) = await coordinator.currentState().loadState {
            #expect(queue.focusedTask?.item.number == 3)
        } else {
            Issue.record("Expected .success")
        }

        await prefs.resetToDefaults()
    }

    @Test("PipelineTaskAIRefiner clamps deltas, rejects hallucinated IDs, and returns .unavailable when disabled")
    func pipelineTaskAIRefinerGuardrails() async {
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let ctx = RankingContext(currentUserLogin: "abraham", scope: scope, now: now)
        let candidate = RankedTask(
            item: makePR(number: 42, sources: [.authoredPR]),
            deterministicScore: 60
        )

        // 1. Disabled pipeline returns .unavailable(.disabledByUser)
        let disabledRefiner = PipelineTaskAIRefiner(pipeline: DisabledAIPipeline())
        let disabledOutcome = await Task.detached {
            await disabledRefiner.refine(topCandidates: [candidate], tier: .onDeviceSimple, context: ctx)
        }.value
        if case .unavailable(.disabledByUser) = disabledOutcome {
            #expect(true)
        } else {
            Issue.record("Expected .unavailable(.disabledByUser)")
        }

        // 2. Stub pipeline returning out-of-range delta gets clamped to +15
        let clampedRefiner = PipelineTaskAIRefiner(
            pipeline: StubAIPipeline(rawRefinements: [
                AIRefinement(canonicalID: candidate.id.rawValue, scoreDelta: 100, rationale: "Urgent")
            ])
        )
        let clampedOutcome = await Task.detached {
            await clampedRefiner.refine(topCandidates: [candidate], tier: .onDeviceSimple, context: ctx)
        }.value
        if case .succeeded(let refs, _) = clampedOutcome {
            #expect(refs.count == 1)
            #expect(refs[0].scoreDelta == 15.0)
        } else {
            Issue.record("Expected clamped .succeeded, got \(clampedOutcome)")
        }

        // 3. Stub pipeline returning hallucinated ID gets rejected by closed-world validateOutput
        let rejectedRefiner = PipelineTaskAIRefiner(
            pipeline: StubAIPipeline(rawRefinements: [
                AIRefinement(canonicalID: "pr:abraham/right-meow#999", scoreDelta: 10, rationale: "Hallucinated")
            ])
        )
        let rejectedOutcome = await Task.detached {
            await rejectedRefiner.refine(topCandidates: [candidate], tier: .onDeviceSimple, context: ctx)
        }.value
        if case .rejected(.validationFailed) = rejectedOutcome {
            #expect(true)
        } else {
            Issue.record("Expected .rejected(.validationFailed), got \(rejectedOutcome)")
        }
    }

    @Test("WorkspaceCoordinator exposes skippedCount, restores tasks on unskipAllTasks, and reads SQLite once per sync")
    func skipCountUnskipAndSingleSnapshotRead() async throws {
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let baseCache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.unskip.\(UUID().uuidString)")
        await prefs.resetToDefaults()

        actor CountingCacheStore: GitHubCacheStore {
            let base: GitHubCacheDatabase
            private(set) var snapshotReadCount = 0

            init(base: GitHubCacheDatabase) { self.base = base }
            func resetReadCount() { snapshotReadCount = 0 }

            func loadWorkspaceSnapshot(scope: WorkspaceScope) async throws -> WorkspaceCacheSnapshot {
                snapshotReadCount += 1
                return try await base.loadWorkspaceSnapshot(scope: scope)
            }
            func applySourceSync(
                accountLogin: String, scope: WorkspaceScope, sourceKind: SourceKind, items: [TaskItem],
                syncMeta: SourceSyncMetadata
            ) async throws {
                try await base.applySourceSync(
                    accountLogin: accountLogin, scope: scope, sourceKind: sourceKind, items: items, syncMeta: syncMeta)
            }
            func applyOptimisticPatch(_ patch: CacheMutationPatch) async throws {
                try await base.applyOptimisticPatch(patch)
            }
            func applyDiscovery(
                accountLogin: String, scope: WorkspaceScope, sourceKind: SourceKind, members: [NodeMembership],
                syncMeta: SourceSyncMetadata
            ) async throws {
                try await base.applyDiscovery(
                    accountLogin: accountLogin, scope: scope, sourceKind: sourceKind, members: members,
                    syncMeta: syncMeta)
            }
            func upsertNodes(
                accountLogin: String, items: [TaskItem], nodeIDs: [TaskCanonicalID: String], tiers: Set<FieldTier>,
                at: Date
            ) async throws {
                try await base.upsertNodes(
                    accountLogin: accountLogin, items: items, nodeIDs: nodeIDs, tiers: tiers, at: at)
            }
            func nodeFetchStates(canonicalIDs: [TaskCanonicalID]) async throws -> [TaskCanonicalID: NodeFetchState] {
                try await base.nodeFetchStates(canonicalIDs: canonicalIDs)
            }
            func recordSourceNotModified(scope: WorkspaceScope, sourceKind: SourceKind, at: Date) async throws {
                try await base.recordSourceNotModified(scope: scope, sourceKind: sourceKind, at: at)
            }
            func recordSourceFailure(
                scope: WorkspaceScope, sourceKind: SourceKind, status: SourceSyncStatus, httpStatus: Int?,
                message: String, nextRetryAt: Date?, actionURL: URL?, at: Date
            ) async throws {
                try await base.recordSourceFailure(
                    scope: scope, sourceKind: sourceKind, status: status, httpStatus: httpStatus, message: message,
                    nextRetryAt: nextRetryAt, actionURL: actionURL, at: at)
            }
            func clearSourceFailure(scope: WorkspaceScope, sourceKind: SourceKind, at: Date?) async throws {
                try await base.clearSourceFailure(scope: scope, sourceKind: sourceKind, at: at)
            }
            func clearTransientSourceRetries(scope: WorkspaceScope) async throws {
                try await base.clearTransientSourceRetries(scope: scope)
            }
            func sourceNextRetryDates(scope: WorkspaceScope) async throws -> [SourceKind: Date] {
                try await base.sourceNextRetryDates(scope: scope)
            }
            func saveWorkspaces(_ workspaces: [WorkspaceSummary], syncedAt: Date) async throws {
                try await base.saveWorkspaces(workspaces, syncedAt: syncedAt)
            }
            func loadWorkspaces() async throws -> [WorkspaceSummary] { try await base.loadWorkspaces() }
            func updateWorkspaceSSOStatus(scope: WorkspaceScope, status: WorkspaceSSOStatus) async throws {
                try await base.updateWorkspaceSSOStatus(scope: scope, status: status)
            }
            func loadRepoCapability(repoFullName: String, now: Date) async throws -> RepoCapability? {
                try await base.loadRepoCapability(repoFullName: repoFullName, now: now)
            }
            func saveRepoCapability(_ capability: RepoCapability, checkedAt: Date, expiresAt: Date) async throws {
                try await base.saveRepoCapability(capability, checkedAt: checkedAt, expiresAt: expiresAt)
            }
            func saveRepoBranches(repoFullName: String, branches: [String], expiresAt: Date) async throws {
                try await base.saveRepoBranches(repoFullName: repoFullName, branches: branches, expiresAt: expiresAt)
            }
            func loadRepoBranches(repoFullName: String) async throws -> [String] {
                try await base.loadRepoBranches(repoFullName: repoFullName)
            }
            func loadWorkspaceRepositories(scope: WorkspaceScope) async throws -> [RepositorySummary] {
                try await base.loadWorkspaceRepositories(scope: scope)
            }
            func replaceWorkspaceRepositories(scope: WorkspaceScope, repos: [RepositorySummary], fetchedAt: Date)
                async throws
            {
                try await base.replaceWorkspaceRepositories(scope: scope, repos: repos, fetchedAt: fetchedAt)
            }
            func cachedAccountLogin() async throws -> String? { try await base.cachedAccountLogin() }
            func updateCachedPullRequest(_ item: TaskItem, scope: WorkspaceScope, fetchedAt: Date) async throws {
                try await base.updateCachedPullRequest(item, scope: scope, fetchedAt: fetchedAt)
            }
            func purgeAllCachedData() async throws { try await base.purgeAllCachedData() }
        }

        let countingCache = CountingCacheStore(base: baseCache)
        let pr1 = makePR(number: 1, sources: [.authoredPR], mergeable: .known(.conflicting))
        let syncClient = StubGitHubSyncClient(workHandler: { _, _ in WorkspaceWorkBatch(authoredPRs: [pr1]) })
        let coordinator = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: countingCache,
            validatorStore: baseCache,
            userStateStore: userDB,
            preferencesStore: prefs,
            now: { self.now }
        )

        // Initial workspace select does 1 SWR read + 1 post-sync read = 2 total (not 4).
        await coordinator.selectWorkspace(scope, currentUserLogin: "abraham")
        await coordinator.waitForActiveSync()
        #expect(await countingCache.snapshotReadCount == 2)

        // Subsequent refresh reads the workspace snapshot exactly once.
        await countingCache.resetReadCount()
        await coordinator.refresh(trigger: .manual)
        await coordinator.waitForActiveSync()
        #expect(await countingCache.snapshotReadCount == 1)

        // Skipping the only task leaves an empty queue with skippedCount == 1.
        await coordinator.skipFocusedTask()
        if case .success(let queue, _) = await coordinator.currentState().loadState {
            #expect(queue.rankedTasks.isEmpty)
            #expect(queue.skippedCount == 1)
        } else {
            Issue.record("Expected .success after skip")
        }

        // Unskipping restores the task and resets skippedCount == 0.
        await coordinator.unskipAllTasks()
        if case .success(let queue, _) = await coordinator.currentState().loadState {
            #expect(queue.focusedTask?.item.number == 1)
            #expect(queue.skippedCount == 0)
        } else {
            Issue.record("Expected .success after unskip")
        }

        await prefs.resetToDefaults()
    }
}
