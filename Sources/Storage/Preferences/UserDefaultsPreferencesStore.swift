import Foundation
package import Domain

/// Actor-isolated, suite-scoped UserDefaults preferences store (off-main).
package actor UserDefaultsPreferencesStore: PreferencesStore {
    private let suiteName: String?
    private let storageKey = "preferences.payload.v1"

    package init(suiteName: String? = "com.abraham.right-meow") {
        self.suiteName = suiteName
    }

    private func makeDefaults() -> UserDefaults {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            return suite
        }
        return .standard
    }

    package func load() async -> AppPreferences {
        assertNotMainThread()
        guard let data = makeDefaults().data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(AppPreferences.self, from: data)
        else {
            return .default
        }
        return decoded
    }

    @discardableResult
    package func update(_ mutate: @Sendable (inout AppPreferences) -> Void) async -> AppPreferences {
        assertNotMainThread()
        var current = await load()
        mutate(&current)
        current.autoRefreshSeconds = min(max(current.autoRefreshSeconds, 30), 600)
        if let encoded = try? JSONEncoder().encode(current) {
            makeDefaults().set(encoded, forKey: storageKey)
        }
        return current
    }

    package func resetToDefaults() async {
        assertNotMainThread()
        makeDefaults().removeObject(forKey: storageKey)
    }
}
