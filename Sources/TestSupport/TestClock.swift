public import Foundation

/// Manually advanced clock whose `now()` is synchronous, so it can back `@Sendable () -> Date` dependencies.
public final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    public init(_ initial: Date = Date(timeIntervalSince1970: 1_796_558_400)) { // 2026-12-06T12:00:00Z
        self.current = initial
    }

    public func now() -> Date {
        lock.withLock { current }
    }

    public func set(_ date: Date) {
        lock.withLock { current = date }
    }

    public func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

/// Counts calls to an async callback (e.g. `onPostActionAdvance`, scheduler refreshes).
public actor CallCounter {
    public private(set) var count = 0

    public init() {}

    public func increment() {
        count += 1
    }
}
