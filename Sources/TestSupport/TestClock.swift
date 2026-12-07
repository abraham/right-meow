package import Foundation

/// Manually advanced clock whose `now()` is synchronous, so it can back `@Sendable () -> Date` dependencies.
package final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    package init(_ initial: Date = Date(timeIntervalSince1970: 1_796_558_400)) {  // 2026-12-06T12:00:00Z
        self.current = initial
    }

    package func now() -> Date {
        lock.withLock { current }
    }

    package func set(_ date: Date) {
        lock.withLock { current = date }
    }

    package func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

/// Counts calls to an async callback (e.g. `onPostActionAdvance`, scheduler refreshes).
package actor CallCounter {
    package private(set) var count = 0

    package init() {}

    package func increment() {
        count += 1
    }
}
