package import Domain
import Foundation

// MARK: - Targeted single-PR GraphQL refetch (used after Event Streams notifications)

extension GitHubSyncClient {
    package func fetchPullRequest(
        owner: String,
        repo: String,
        number: Int,
        currentUserLogin: String
    ) async throws -> TaskItem? {
        assertNotMainThread()
        let includeProjectStatus = GitHubAuthClient.canReadProjects(grantedScopes: await grantedScopes())
        let document = GitHubGraphQLQueries.singlePullRequest(
            number: number,
            includeProjectStatus: includeProjectStatus
        )
        let graphqlURL = await executor.baseURL.appendingPathComponent("graphql")
        let body = try JSONEncoder().encode(
            GraphQLRequestPayload(
                query: document,
                variables: [
                    "owner": owner,
                    "name": repo,
                ]
            )
        )
        let response = try await executor.execute(
            method: "POST",
            url: graphqlURL,
            operation: "GraphQL SinglePullRequestRefresh \(owner)/\(repo)#\(number)",
            body: body,
            isIdempotentRead: true
        )

        let decoded: SinglePullRequestGraphQLResponseDTO
        do {
            decoded = try JSONDecoder().decode(SinglePullRequestGraphQLResponseDTO.self, from: response.body)
        } catch {
            throw GitHubAPIError.decoding(
                endpoint: "POST /graphql",
                message: GitHubAPIError.describeDecodingError(error)
            )
        }

        let responseResetAt =
            decoded.data?.rateLimit.flatMap { SyncMappers.parseISO8601($0.resetAt) }
            ?? GitHubRequestExecutor.parseRateLimitReset(headers: response.headers, now: now())
        let headerSSO = GitHubRequestExecutor.headerValue("X-GitHub-SSO", in: response.headers)
            .map(GitHubRequestExecutor.parseSSOHeader)
        let mappedErrors = SyncMappers.mapGraphQLErrors(
            decoded.errors ?? [],
            rateLimitResetAt: responseResetAt,
            ssoOrganization: headerSSO?.organization ?? owner,
            ssoAuthorizationURL: headerSSO?.authorizationURL
        )
        for error in mappedErrors {
            if case .rateLimited(let resource, let resetAt, let isSecondary) = error {
                await executor.recordRateLimited(
                    resource: resource,
                    resetAt: resetAt,
                    isSecondary: isSecondary
                )
            }
        }
        guard let data = decoded.data else {
            if let firstError = mappedErrors.first {
                throw firstError
            }
            return nil
        }

        if let rateLimit = data.rateLimit {
            await executor.recordGraphQLRateLimit(
                cost: rateLimit.cost,
                remaining: rateLimit.remaining,
                resetAt: SyncMappers.parseISO8601(rateLimit.resetAt)
            )
        }

        guard let prNode = data.repository?.pullRequest else {
            if let firstError = mappedErrors.first {
                throw firstError
            }
            return nil
        }
        return SyncMappers.mapPullRequestNode(prNode, currentUserLogin: currentUserLogin)
    }
}
