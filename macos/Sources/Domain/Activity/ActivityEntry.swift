package import Foundation

package enum ActivityCategory: String, Codable, Equatable, Sendable {
    case api
    case action
    case ai
    case auth
}

package enum ActivityOutcome: String, Codable, Equatable, Sendable {
    case ok
    case warning
    case error
}

package enum ActivityFilter: String, Equatable, CaseIterable, Sendable {
    case all
    case api
    case actions
    case errors
}

package struct ActivityEntry: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let timestamp: Date
    package let category: ActivityCategory
    package let summary: String
    package let endpointOrAction: String
    package let httpStatus: Int?
    package let durationMilliseconds: Int?
    package let outcome: ActivityOutcome
    package let redactedDetails: String?
    /// GitHub page the entry is about (e.g. the merged PR), when there is one.
    package let webURL: URL?

    package init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        category: ActivityCategory,
        summary: String,
        endpointOrAction: String,
        httpStatus: Int? = nil,
        durationMilliseconds: Int? = nil,
        outcome: ActivityOutcome,
        redactedDetails: String? = nil,
        webURL: URL? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.summary = summary
        self.endpointOrAction = endpointOrAction
        self.httpStatus = httpStatus
        self.durationMilliseconds = durationMilliseconds
        self.outcome = outcome
        self.redactedDetails = redactedDetails
        self.webURL = webURL
    }
}
