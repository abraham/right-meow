public import Foundation

public struct GraphQLErrorItem: Equatable, Sendable {
    public let type: String?
    public let message: String

    public init(type: String? = nil, message: String) {
        self.type = type
        self.message = message
    }
}

public enum GitHubAPIError: Error, Equatable, Sendable {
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
}
