#if UITesting
    import Foundation
    import AppComposition

    extension AppDependencies {
        /// Production dependencies, or seeded offline fixtures when launched with `--uitesting`.
        @concurrent
        static func forLaunch(_ options: UITestingLaunchOptions) async throws -> AppDependencies {
            guard options.isUITesting else {
                return try .production()
            }
            let scenario = options.scenario ?? .authenticatedFocus
            if scenario == .storageUnavailable {
                try await UITestingStorageFailure.shared.failFirstAttempt()
            }
            let seeded = try await UITestingFixtureSeeder.makeContext(for: scenario)
            return seeded.makeDependencies()
        }
    }

    /// Fails the first storage open for the `storage-unavailable` scenario so Try Again can succeed.
    actor UITestingStorageFailure {
        static let shared = UITestingStorageFailure()
        private var hasFailed = false

        func failFirstAttempt() throws(StorageStartupError) {
            guard !hasFailed else { return }
            hasFailed = true
            throw StorageStartupError(
                component: .userState,
                location: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
                    "RightMeow/user-state.sqlite"),
                reason: "SQLite error 10: disk I/O error (simulated by --uitesting)"
            )
        }
    }
#endif
