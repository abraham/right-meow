/// GraphQL documents sent by `GitHubSyncClient`.
enum GitHubGraphQLQueries {
    /// GitHub sub-issues support up to 8 levels total (at most 7 ancestors above any issue).
    private static func parentChainSelection(depth: Int, indent: String) -> String {
        guard depth > 0 else { return "" }
        let inner = parentChainSelection(depth: depth - 1, indent: indent + "  ")
        let innerBlock = inner.isEmpty ? "" : "\n\(inner)"
        return
            "\(indent)parent {\n\(indent)  number\n\(indent)  repository { name owner { login } }\(innerBlock)\n\(indent)}"
    }

    private static let workNodeFragment = """
        fragment WorkNodeFields on SearchResultItem {
          __typename
          ... on PullRequest {
            number
            title
            url
            state
            isDraft
            updatedAt
            additions
            deletions
            repository { name isArchived owner { login } }
            author { login __typename }
            mergeable
            mergeStateStatus
            reviewDecision
            reviewRequests(first: 20) {
              nodes {
                requestedReviewer {
                  __typename
                  ... on User { login }
                  ... on Team { slug }
                }
              }
            }
            commits(last: 1) {
              nodes {
                commit {
                  statusCheckRollup {
                    state
                    contexts(first: 50) {
                      nodes {
                        __typename
                        ... on CheckRun { conclusion status }
                        ... on StatusContext { state }
                      }
                    }
                  }
                }
              }
            }
            reviewThreads(first: 20) {
              nodes { isResolved }
            }
            comments(last: 1) {
              nodes { author { login __typename } updatedAt }
            }
          }
          ... on Issue {
            number
            title
            url
            state
            updatedAt
            repository { name isArchived owner { login } }
            author { login __typename }
            issueType { name }
            labels(first: 20) {
              nodes { name }
            }
        \(parentChainSelection(depth: 7, indent: "    "))
            comments(last: 1) {
              nodes { author { login __typename } updatedAt }
            }
          }
        }
        """

    static let batchedWorkspaceWork = """
        query WorkspaceWorkQuery(
          $authoredPRsQuery: String!,
          $assignedPRsQuery: String!,
          $reviewRequestedPRsQuery: String!,
          $assignedIssuesQuery: String!,
          $mentionedItemsQuery: String!
        ) {
          rateLimit { cost remaining resetAt }
          authoredPRs: search(query: $authoredPRsQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
          assignedPRs: search(query: $assignedPRsQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
          reviewRequestedPRs: search(query: $reviewRequestedPRsQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
          assignedIssues: search(query: $assignedIssuesQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
          mentionedItems: search(query: $mentionedItemsQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
        }
        \(workNodeFragment)
        """

    static let batchedPersonalWorkspaceWork = """
        query WorkspaceWorkQuery(
          $authoredPRsQuery: String!,
          $assignedPRsQuery: String!,
          $reviewRequestedPRsQuery: String!,
          $assignedIssuesQuery: String!,
          $mentionedItemsQuery: String!,
          $namespaceItemsQuery: String!
        ) {
          rateLimit { cost remaining resetAt }
          authoredPRs: search(query: $authoredPRsQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
          assignedPRs: search(query: $assignedPRsQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
          reviewRequestedPRs: search(query: $reviewRequestedPRsQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
          assignedIssues: search(query: $assignedIssuesQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
          mentionedItems: search(query: $mentionedItemsQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
          namespaceItems: search(query: $namespaceItemsQuery, type: ISSUE, first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
        }
        \(workNodeFragment)
        """

    static let singleAliasPage = """
        query WorkspaceWorkPage($searchQuery: String!, $afterCursor: String!) {
          rateLimit { cost remaining resetAt }
          search(query: $searchQuery, type: ISSUE, first: 50, after: $afterCursor) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
        }
        \(workNodeFragment)
        """

    static let repoCopilotCapability = """
        query RepoCopilotCapability($owner: String!, $name: String!) {
          repository(owner: $owner, name: $name) {
            id
            defaultBranchRef { name }
            suggestedActors(capabilities: [CAN_BE_ASSIGNED], first: 100) {
              nodes {
                login
                __typename
                ... on Bot { id }
              }
            }
            customAgentsTree: object(expression: "HEAD:.github/agents") {
              ... on Tree {
                entries { name }
              }
            }
          }
        }
        """
}
