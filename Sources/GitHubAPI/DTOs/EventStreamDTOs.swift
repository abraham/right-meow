package import Domain
import Foundation

// MARK: - GitHub Event Streams wire encodings (kept in GitHubAPI, never Domain)

extension GitHubEventType {
    package var apiValue: String {
        switch self {
        case .pullRequestReviewSubmitted:
            "com.github.pull_request.review.submitted.v1"
        case .pullRequestStateChanged:
            "com.github.pull_request.state.changed.v1"
        case .pullRequestHeadChanged:
            "com.github.pull_request.head.changed.v1"
        case .pullRequestMergeConflict:
            "com.github.pull_request.merge_conflict.v1"
        case .pullRequestCheckSuiteStatusChanged:
            "com.github.pull_request.check_suite.status.changed.v1"
        case .unknown(let raw):
            raw
        }
    }

    package init(apiValue: String) {
        switch apiValue {
        case "com.github.pull_request.review.submitted.v1":
            self = .pullRequestReviewSubmitted
        case "com.github.pull_request.state.changed.v1":
            self = .pullRequestStateChanged
        case "com.github.pull_request.head.changed.v1":
            self = .pullRequestHeadChanged
        case "com.github.pull_request.merge_conflict.v1":
            self = .pullRequestMergeConflict
        case "com.github.pull_request.check_suite.status.changed.v1":
            self = .pullRequestCheckSuiteStatusChanged
        default:
            self = .unknown(apiValue)
        }
    }
}

// MARK: - Event Subscriptions REST & SSE DTOs

struct CreateSubscriptionRequestDTO: Encodable {
    let resourceURL: String
    let eventTypes: [String]

    enum CodingKeys: String, CodingKey {
        case resourceURL = "resource_url"
        case eventTypes = "event_types"
    }
}

struct EventSubscriptionDTO: Decodable {
    let id: String
    let resourceURL: String
    let eventTypes: [String]
    let createdAt: String
    let expiresAt: String
    let url: String?
    let eventsURL: String?

    enum CodingKeys: String, CodingKey {
        case id
        case resourceURL = "resource_url"
        case eventTypes = "event_types"
        case createdAt = "created_at"
        case expiresAt = "expires_at"
        case url
        case eventsURL = "events_url"
    }

    func toDomain() throws -> GitHubEventSubscription {
        guard let resource = URL(string: resourceURL) else {
            throw GitHubAPIError.decoding(
                endpoint: "/event-subscriptions",
                message: "Invalid resource_url: \(resourceURL)"
            )
        }
        guard let created = SyncMappers.parseISO8601(createdAt),
            let expires = SyncMappers.parseISO8601(expiresAt)
        else {
            throw GitHubAPIError.decoding(
                endpoint: "/event-subscriptions",
                message: "Invalid timestamp on subscription \(id)"
            )
        }
        return GitHubEventSubscription(
            id: id,
            resourceURL: resource,
            eventTypes: eventTypes.map(GitHubEventType.init(apiValue:)),
            createdAt: created,
            expiresAt: expires,
            url: url.flatMap(URL.init(string:)),
            eventsURL: eventsURL.flatMap(URL.init(string:))
        )
    }
}

struct EventSubscriptionListDTO: Decodable {
    let subscriptions: [EventSubscriptionDTO]
}

struct StreamEndDTO: Decodable {
    let outcome: String
    let reason: String?
}

struct CloudEventDTO: Decodable {
    struct DataDTO: Decodable {
        let apiURL: String?
        let conclusion: String?

        enum CodingKeys: String, CodingKey {
            case apiURL = "api_url"
            case conclusion
        }
    }

    let id: String?
    let type: String?
    let time: String?
    let data: DataDTO?
}
