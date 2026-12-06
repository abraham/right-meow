public import Foundation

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

    public func setISO8601(_ raw: String) throws {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: raw) else {
            throw StepError.assertionFailed("Invalid ISO-8601 date: \(raw)")
        }
        set(date)
    }

    public func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}
