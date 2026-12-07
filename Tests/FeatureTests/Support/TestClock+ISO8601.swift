import Foundation
public import TestSupport

extension TestClock {
    public func setISO8601(_ raw: String) throws {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: raw) else {
            throw StepError.assertionFailed("Invalid ISO-8601 date: \(raw)")
        }
        set(date)
    }
}
