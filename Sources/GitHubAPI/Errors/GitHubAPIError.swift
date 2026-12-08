package import Foundation

package struct GraphQLErrorItem: Equatable, Sendable {
    package let type: String?
    package let message: String

    package init(type: String? = nil, message: String) {
        self.type = type
        self.message = message
    }
}

package enum GitHubEventStreamError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedHost(host: String)
    case previewNotEnabled(message: String)
    case subscriptionNotFound(id: String)
    case subscriptionLimitReached(message: String)
    case invalidSubscriptionRequest(message: String, details: [String])
    case unexpectedContentType(String?)
    case retryableServerError(statusCode: Int, retryAfterSeconds: TimeInterval?, message: String?)

    package var errorDescription: String? {
        switch self {
        case .unsupportedHost(let host):
            return "GitHub Event Streams is only available on github.com (not \(host))."
        case .previewNotEnabled(let message):
            return message
        case .subscriptionNotFound(let id):
            return "Event subscription \(id) was not found or has expired."
        case .subscriptionLimitReached(let message):
            return message
        case .invalidSubscriptionRequest(let message, let details):
            if details.isEmpty { return message }
            return "\(message): \(details.joined(separator: "; "))"
        case .unexpectedContentType(let contentType):
            return "Unexpected event stream content type: \(contentType ?? "missing")."
        case .retryableServerError(let statusCode, _, let message):
            return message ?? "GitHub Event Streams server error (HTTP \(statusCode))."
        }
    }
}

package enum GitHubAPIError: Error, LocalizedError, Equatable, Sendable {
    case unauthorized(message: String)
    case ssoRequired(organization: String?, authorizationURL: URL?)
    case rateLimited(resource: String, resetAt: Date?, isSecondary: Bool)
    case forbidden(message: String, missingScope: String?)
    case notFound(path: String)
    case validationFailed(message: String, details: [String])
    case serverError(statusCode: Int, message: String?)
    case graphQLErrors([GraphQLErrorItem])
    case network(code: Int, message: String)
    case decoding(endpoint: String, message: String)
    case notImplemented(String)

    package var errorDescription: String? {
        switch self {
        case .unauthorized(let message):
            return message
        case .ssoRequired(let organization, _):
            if let organization {
                return "SAML SSO authorization is required for \(organization)."
            }
            return "SAML SSO authorization is required."
        case .rateLimited(let resource, _, _):
            return "GitHub API rate limit reached for \(resource)."
        case .forbidden(let message, let missingScope):
            if let missingScope {
                return "\(message) (missing scope: \(missingScope))"
            }
            return message
        case .notFound(let path):
            return "GitHub endpoint not found (\(path))."
        case .validationFailed(let message, let details):
            if details.isEmpty { return message }
            return "\(message): \(details.joined(separator: "; "))"
        case .serverError(let statusCode, let message):
            return message ?? "GitHub server error (HTTP \(statusCode))."
        case .graphQLErrors(let items):
            return items.map(\.message).joined(separator: "; ")
        case .network(_, let message):
            return message
        case .decoding(let endpoint, let message):
            return "Failed to decode response from \(endpoint): \(message)"
        case .notImplemented(let detail):
            return detail
        }
    }

    package static func describeDecodingError(_ error: any Error) -> String {
        guard let decodingError = error as? DecodingError else {
            return error.localizedDescription
        }
        switch decodingError {
        case .keyNotFound(let key, let context):
            let path = formatCodingPath(context.codingPath)
            return "Missing key '\(key.stringValue)' at \(path)"
        case .typeMismatch(let type, let context):
            let path = formatCodingPath(context.codingPath)
            return "Type mismatch for \(type) at \(path): \(context.debugDescription)"
        case .valueNotFound(let type, let context):
            let path = formatCodingPath(context.codingPath)
            return "Null value for \(type) at \(path)"
        case .dataCorrupted(let context):
            let path = formatCodingPath(context.codingPath)
            return "Invalid data at \(path): \(context.debugDescription)"
        @unknown default:
            return decodingError.localizedDescription
        }
    }

    private static func formatCodingPath(_ codingPath: [any CodingKey]) -> String {
        guard !codingPath.isEmpty else { return "root" }
        var result = ""
        for key in codingPath {
            if let index = key.intValue {
                result += "[\(index)]"
            } else {
                if !result.isEmpty { result += "." }
                result += key.stringValue
            }
        }
        return result
    }
}
