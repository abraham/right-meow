import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage
import TestSupport
import Testing

/// Live, read-only check of the fetch redesign's budgets (docs/github-fetch-redesign.md §2) using the app's real sync
/// path. Skipped unless `macos/scripts/bench-sync.sh` provides a token and workspace; never runs in CI.
@Suite("Live sync benchmark")
struct LiveSyncBenchmarkTests {
    private static let environment = ProcessInfo.processInfo.environment

    @Test(
        "Sync budgets hold against a real workspace",
        .enabled(if: environment["RIGHT_MEOW_BENCH_SCOPE"] != nil && environment["RIGHT_MEOW_BENCH_TOKEN"] != nil)
    )
    func syncBudgets() async throws {
        let env = Self.environment
        let token = try #require(env["RIGHT_MEOW_BENCH_TOKEN"])
        let login = try #require(env["RIGHT_MEOW_BENCH_LOGIN"])
        let qualifier = try #require(env["RIGHT_MEOW_BENCH_SCOPE"])
        let grantedScopes = (env["RIGHT_MEOW_BENCH_OAUTH_SCOPES"] ?? "").split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        let steadyRuns = Int(env["RIGHT_MEOW_BENCH_RUNS"] ?? "") ?? 3
        let pause = Double(env["RIGHT_MEOW_BENCH_PAUSE"] ?? "") ?? 5
        let scope: WorkspaceScope =
            qualifier.hasPrefix("org:")
            ? .organization(login: String(qualifier.dropFirst(4))) : .personal(ownerLogin: login)

        let traces = TraceLog()
        let executor = GitHubRequestExecutor(
            transport: URLSessionHTTPTransport(),
            rateLimitTracker: RateLimitTracker(),
            tokenProvider: { token },
            traceHandler: { await traces.record($0) }
        )
        let client = GitHubSyncClient(executor: executor, grantedScopes: { grantedScopes })
        let cache = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.bench.\(UUID().uuidString)")
        await prefs.resetToDefaults()
        let firstCard = FirstCardClock()
        let coordinator = WorkspaceCoordinator(
            syncClient: client, cacheStore: cache, validatorStore: cache, userStateStore: userDB,
            preferencesStore: prefs,
            observer: { state in
                if case .success(let queue, _) = state.loadState, !queue.rankedTasks.isEmpty {
                    await firstCard.mark()
                }
            }
        )

        // Cold start: empty cache, so every discovered node is hydrated (top candidates first).
        let coldStart = ContinuousClock.now
        await firstCard.begin()
        await coordinator.selectWorkspace(scope, currentUserLogin: login)
        await coordinator.waitForActiveSync()
        let coldMs = Self.ms(coldStart.duration(to: .now))
        let firstCardMs = await firstCard.elapsedMs
        // Let focused-card enrichment finish so it's counted with the cold sync, not the steady state.
        for _ in 0..<150 where await coordinator.currentState().focusedDetail == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        let cold = await traces.drain()
        let rankedCount: Int =
            if case .success(let queue, _) = await coordinator.currentState().loadState { queue.rankedTasks.count } else
            { 0 }

        // Steady state: nothing changed and TTLs are fresh, so syncs should be discovery only.
        var steady: [(wallMs: Int, graphQL: [APITraceEvent], all: [APITraceEvent])] = []
        for _ in 0..<steadyRuns {
            try await Task.sleep(for: .seconds(pause))
            let start = ContinuousClock.now
            await coordinator.refresh(trigger: .background)
            await coordinator.waitForActiveSync()
            let wall = Self.ms(start.duration(to: .now))
            let events = await traces.drain()
            steady.append((wall, events.filter(Self.isWorkGraphQL), events))
        }

        let coldGraphQL = cold.filter { $0.operation.hasPrefix("GraphQL") }
        let focused = cold.filter { $0.operation.hasPrefix("GraphQL Focused") }
        let all = cold + steady.flatMap(\.all)
        let largestMs = all.filter { $0.operation.hasPrefix("GraphQL") }.map(\.durationMilliseconds).max() ?? 0
        let timeouts = all.filter {
            [502, 504].contains($0.statusCode ?? 0) || $0.errorSummary?.contains("timed out") == true
        }
        let steadyWall = steady.map(\.wallMs).sorted()
        let steadyRequests = steady.map(\.graphQL.count)

        func row(_ metric: String, _ value: String, _ budget: String, _ ok: Bool) {
            print("BENCH | \(metric) | \(value) | \(budget) | \(ok ? "✅" : "❌") |")
        }
        print("BENCH | Metric | Measured | Budget | |")
        print("BENCH | :--- | ---: | :--- | :---: |")
        print("BENCH | Ranked tasks / cold GraphQL requests | \(rankedCount) / \(coldGraphQL.count) | — | |")
        row(
            "Cold start to first ranked card", "\(firstCardMs.map(String.init) ?? "—") ms", "≤ 4,000 ms",
            (firstCardMs ?? .max) <= 4_000)
        row("Cold sync total (all hydration)", "\(coldMs) ms", "—", true)
        row(
            "Steady-state sync wall time (median, max of \(steadyRuns))",
            "\(steadyWall[steadyWall.count / 2]) ms, \(steadyWall.last ?? 0) ms", "≤ 2,000 ms",
            steadyWall[steadyWall.count / 2] <= 2_000)
        row(
            "Steady-state work GraphQL requests per sync", steadyRequests.map(String.init).joined(separator: ", "),
            "≤ 6", steadyRequests.allSatisfy { $0 <= 6 })
        row("Largest single GraphQL request", "\(largestMs) ms", "≤ 4,000 ms (ceiling 6,000)", largestMs <= 4_000)
        row("502/504 timeouts", "\(timeouts.count)", "0", timeouts.isEmpty)
        row("Focused card requests (+ avatars)", "\(focused.count)", "1", focused.count == 1)
        for event in coldGraphQL.sorted(by: { $0.durationMilliseconds > $1.durationMilliseconds }).prefix(5) {
            print("BENCH-SLOWEST \(event.operation): \(event.durationMilliseconds) ms \(event.detail ?? "")")
        }
        if env["RIGHT_MEOW_BENCH_VERBOSE"] != nil {
            for (label, events) in [("cold", cold)]
                + steady.enumerated().map { ("steady \($0.offset + 1)", $0.element.all) }
            {
                let origin = events.map(\.timestamp).min() ?? Date()
                for event in events where event.operation.hasPrefix("GraphQL") {
                    let offset = Int(event.timestamp.timeIntervalSince(origin) * 1_000)
                    print(
                        "BENCH-TRACE \(label) +\(offset) ms \(event.operation): \(event.durationMilliseconds) ms "
                            + "\(event.statusCode.map(String.init) ?? "-") \(event.detail ?? "")")
                }
            }
        }

        // Request counts and timeouts are deterministic; latency budgets vary with GitHub and are reported above.
        #expect(steadyRequests.allSatisfy { $0 <= 6 })
        #expect(timeouts.isEmpty)
        #expect(focused.count <= 1)
        #expect(largestMs <= 6_000)
        await prefs.resetToDefaults()
    }

    private static func isWorkGraphQL(_ event: APITraceEvent) -> Bool {
        ["GraphQL WorkspaceDiscovery", "GraphQL WorkHydration", "GraphQL PullRequestMergeStates"].contains {
            event.operation.hasPrefix($0)
        }
    }

    private static func ms(_ duration: Duration) -> Int {
        Int(duration.components.seconds * 1_000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }
}

private actor TraceLog {
    private var events: [APITraceEvent] = []

    func record(_ event: APITraceEvent) {
        events.append(event)
    }

    func drain() -> [APITraceEvent] {
        defer { events.removeAll() }
        return events
    }
}

private actor FirstCardClock {
    private var startedAt: ContinuousClock.Instant?
    private(set) var elapsedMs: Int?

    func begin() {
        startedAt = .now
        elapsedMs = nil
    }

    func mark() {
        guard elapsedMs == nil, let startedAt else { return }
        let elapsed = startedAt.duration(to: .now)
        elapsedMs = Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }
}
