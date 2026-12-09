import Domain
import Foundation
import GitHubAPI
import Storage

// MARK: - Sync failure descriptions & Activity Log entries

extension WorkspaceCoordinator {
    /// Errors thrown after an HTTP 200 (or outside HTTP transport) are not captured as error traces
    /// by `GitHubRequestExecutor`, so record them explicitly in the Activity Log.
    static func requiresExplicitSyncActivityEntry(_ error: GitHubAPIError) -> Bool {
        switch error {
        case .decoding, .graphQLErrors, .notImplemented:
            return true
        case .unauthorized, .ssoRequired, .rateLimited, .forbidden, .notFound, .validationFailed, .serverError,
            .network:
            return false
        }
    }

    func recordSyncFailureActivity(
        endpoint: String,
        status: SourceSyncStatus,
        httpStatus: Int?,
        summary: String,
        error: any Error,
        at timestamp: Date
    ) async {
        let outcome: ActivityOutcome =
            switch status {
            case .rateLimited, .ssoRequired, .permissionDenied:
                .warning
            case .error, .ok:
                .error
            }
        let rawDetails = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
        await onActivityEntry(
            ActivityEntry(
                timestamp: timestamp,
                category: .api,
                summary: SecretRedactor.redact(summary),
                endpointOrAction: endpoint,
                httpStatus: httpStatus,
                outcome: outcome,
                redactedDetails: SecretRedactor.redact(rawDetails)
            )
        )
    }

    static func describeFailure(
        _ error: GitHubAPIError,
        sourceName: String,
        scope: WorkspaceScope
    ) -> (SourceSyncStatus, Int?, String, Date?, URL?) {
        switch error {
        case .rateLimited(_, let resetAt, _):
            return (.rateLimited, 403, "\(sourceName) rate-limited", resetAt, nil)
        case .ssoRequired(let org, let url):
            let resolvedOrg = org ?? Self.organizationLogin(for: scope)
            let suffix = resolvedOrg.map { " for \($0)" } ?? ""
            return (.ssoRequired, 403, "\(sourceName) requires SAML SSO authorization\(suffix)", nil, url)
        case .forbidden(let message, _):
            return (.permissionDenied, 403, "\(sourceName) unavailable: \(message)", nil, nil)
        case .notFound:
            return (.permissionDenied, 404, "\(sourceName) unavailable on this account/repo", nil, nil)
        case .unauthorized(let message):
            return (.error, 401, "\(sourceName) unauthorized: \(message)", nil, nil)
        case .decoding(_, let message):
            return (.error, nil, "\(sourceName) failed to decode: \(message)", nil, nil)
        case .serverError(let statusCode, let message):
            let suffix = message.map { ": \($0)" } ?? ""
            return (.error, statusCode, "\(sourceName) server error (HTTP \(statusCode))\(suffix)", nil, nil)
        case .graphQLErrors(let items):
            let detail = items.map(\.message).joined(separator: "; ")
            let suffix = detail.isEmpty ? "" : ": \(detail)"
            return (.error, nil, "\(sourceName) GraphQL error\(suffix)", nil, nil)
        case .network(_, let message):
            return (.error, nil, "\(sourceName) network error: \(message)", nil, nil)
        case .validationFailed(let message, let details):
            let extra = details.isEmpty ? "" : " (\(details.joined(separator: "; ")))"
            return (.error, 422, "\(sourceName) validation failed: \(message)\(extra)", nil, nil)
        case .notImplemented(let detail):
            return (.error, nil, "\(sourceName) failed to sync: \(detail)", nil, nil)
        }
    }

    static func mapFatalFailure(
        _ error: GitHubAPIError,
        scope: WorkspaceScope
    ) -> (WorkspaceErrorDisplay, RetryDescriptor) {
        switch error {
        case .unauthorized(let message):
            return (
                WorkspaceErrorDisplay(title: "GitHub authorization expired", message: message),
                RetryDescriptor(label: "Re-authenticate", kind: .reauthenticate)
            )
        case .ssoRequired(let org, let url):
            let resolvedOrg = org ?? Self.organizationLogin(for: scope)
            let retry: RetryDescriptor =
                url.map { RetryDescriptor(label: "Authorize SSO", kind: .openSSO($0)) }
                ?? RetryDescriptor(label: "Try Again", kind: .refresh)
            return (
                WorkspaceErrorDisplay(
                    title: "SAML SSO authorization required",
                    message: "Authorize your GitHub token\(resolvedOrg.map { " for \($0)" } ?? "") and try again."
                ),
                retry
            )
        case .rateLimited(_, let resetAt, _):
            let note =
                resetAt.map { "Rate limit resets at \($0.formatted(date: .omitted, time: .shortened))." }
                ?? "GitHub API rate limit exceeded."
            return (
                WorkspaceErrorDisplay(title: "GitHub API rate-limited", message: note),
                RetryDescriptor(label: "Try Again", kind: .refresh)
            )
        default:
            return (
                WorkspaceErrorDisplay(title: "Couldn't load tasks from GitHub", message: error.localizedDescription),
                RetryDescriptor(label: "Try Again", kind: .refresh)
            )
        }
    }

    private static func organizationLogin(for scope: WorkspaceScope) -> String? {
        if case .organization(let login) = scope {
            return login
        }
        return nil
    }
}
