import Foundation
import Testing
import Domain
import GitHubAPI
import Storage
import AI
import AppCore

private actor SwappableWorkSyncClient: GitHubSyncProviding {
    private var batch: WorkspaceWorkBatch

    init(batch: WorkspaceWorkBatch) {
        self.batch = batch
    }

    func setBatch(_ newBatch: WorkspaceWorkBatch) {
        self.batch = newBatch
    }

    func fetchWorkspaceWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkspaceWorkBatch { batch }
    func fetchNotifications(validator: HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> {
        .modified(PaginatedItems(items: []), validator: nil)
    }
    func fetchCopilotTasks(scope: WorkspaceScope, validator: HTTPValidator?) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> {
        .modified(PaginatedItems(items: []), validator: nil)
    }
    func fetchFocusedPRDetails(owner: String, repo: String, number: Int, headSHA: String?) async throws -> FocusedPRDetails { FocusedPRDetails() }
    func fetchRecentComments(owner: String, repo: String, number: Int) async throws -> [TaskCommentSummary] { [] }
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
                metadata: AIExecutionMetadata(tier: request.requestedTier, modelID: "stub-model", durationMilliseconds: 12, wasCached: false)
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

    @Test("Passive background refresh holds focus within +12 pt hysteresis, promotes immediately on manual refresh or higher critical tier")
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

        let syncClient = SwappableWorkSyncClient(batch: WorkspaceWorkBatch(reviewRequestedPRs: [pr1]))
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
        await syncClient.setBatch(WorkspaceWorkBatch(authoredPRs: [pr2], reviewRequestedPRs: [pr1]))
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
        await syncClient.setBatch(WorkspaceWorkBatch(authoredPRs: [pr2, pr3], reviewRequestedPRs: [pr1]))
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
                AIRefinement(canonicalID: candidate.id.rawValue, scoreDelta: 100, rationale: "Urgent"),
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
                AIRefinement(canonicalID: "pr:abraham/right-meow#999", scoreDelta: 10, rationale: "Hallucinated"),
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
}
