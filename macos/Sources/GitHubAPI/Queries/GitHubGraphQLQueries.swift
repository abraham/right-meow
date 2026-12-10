/// GraphQL documents sent by `GitHubSyncClient`. Issue/PR work selections are generated from `WorkFieldProfile`s.
package enum GitHubGraphQLQueries {
    /// `__typename` plus one inline fragment per node kind that has fields, in `WorkField` declaration order.
    package static func selection(for profile: WorkFieldProfile) -> String {
        var parts = ["__typename"]
        for kind in WorkNodeKind.allCases {
            let fields = WorkField.allCases.filter { $0 != .typeName && profile.fields(for: kind).contains($0) }
            guard !fields.isEmpty else { continue }
            let body = fields.map { $0.selection(for: kind) }.joined(separator: "\n")
            parts.append("... on \(kind.rawValue) {\n\(body)\n}")
        }
        return parts.joined(separator: "\n")
    }

    /// Nodes per work-search page. PR nodes are expensive on large repos (checks, reviews, mergeability): 25 PRs in a
    /// large org measured 10–11 s (HTTP 502/504 past GitHub's 10 s GraphQL timeout); 10 measured 4–6 s.
    static let workSearchPageSize = 10

    /// PR IDs per `pullRequestMergeStates` request; `mergeStateStatus` costs ~0.5 s per PR on large repos (10 measured
    /// 5.3 s). Few PRs qualify (2 of 21 in a large org), so small batches cost little.
    static let mergeStateBatchSize = 5

    /// One page of one work search, under the slice's alias so a single response DTO decodes every search.
    package static func workSearchPage(slice: WorkSearchSlice, includeProjectStatus: Bool) -> String {
        let profile = WorkFieldProfile.search(slice, includeProjectStatus: includeProjectStatus)
        return """
            query WorkspaceWorkSearch($searchQuery: String!, $afterCursor: String) {
              rateLimit { cost remaining resetAt }
              \(slice.graphQLField): search(query: $searchQuery, type: ISSUE, first: \(workSearchPageSize), after: $afterCursor) {
                pageInfo { hasNextPage endCursor }
                nodes {
            \(selection(for: profile))
                }
              }
            }
            """
    }

    /// Identity-only discovery pages are cheap (~2 s for up to 100 results in a large org), so one page covers most
    /// users. Review requests also select `reviewRequests`, so they use a smaller page.
    static func discoveryPageSize(for slice: WorkSearchSlice) -> Int {
        slice == .reviewRequested ? 50 : 100
    }

    /// One page of one discovery search (identity fields only), under the slice's alias.
    package static func discoverySearchPage(slice: WorkSearchSlice) -> String {
        """
        query WorkspaceDiscovery($searchQuery: String!, $afterCursor: String) {
          rateLimit { cost remaining resetAt }
          \(slice.graphQLField): search(query: $searchQuery, type: ISSUE, first: \(discoveryPageSize(for: slice)), after: $afterCursor) {
            pageInfo { hasNextPage endCursor }
            nodes {
        \(selection(for: .discovery(slice)))
            }
          }
        }
        """
    }

    /// Fetches specific nodes by ID. IDs are interpolated because request variables are string-typed; callers must
    /// pass only GitHub node IDs (`[A-Za-z0-9_-]`).
    package static func nodes(ids: [String], profile: WorkFieldProfile, operationName: String) -> String {
        let idList = ids.map { "\"\($0)\"" }.joined(separator: ", ")
        return """
            query \(operationName) {
              rateLimit { cost remaining resetAt }
              nodes(ids: [\(idList)]) {
            \(selection(for: profile))
              }
            }
            """
    }

    /// Resolves `mergeStateStatus` for ready-to-merge candidates.
    static func pullRequestMergeStates(ids: [String]) -> String {
        nodes(ids: ids, profile: .mergeStates, operationName: "PullRequestMergeStates")
    }

    /// Targeted single-PR refetch used when an Event Streams notification arrives.
    /// `number` is interpolated (it's an `Int`) because GraphQL variables are string-typed.
    package static func singlePullRequest(number: Int, includeProjectStatus: Bool) -> String {
        """
        query SinglePullRequestRefresh($owner: String!, $name: String!) {
          rateLimit { cost remaining resetAt }
          repository(owner: $owner, name: $name) {
            pullRequest(number: \(number)) {
        \(selection(for: .singlePullRequest(includeProjectStatus: includeProjectStatus)))
            }
          }
        }
        """
    }

    /// `number` is interpolated (it's an `Int`) because request variables are string-typed.
    static func pullRequestMergeOptions(number: Int) -> String {
        """
        query PullRequestMergeOptions($owner: String!, $name: String!) {
          repository(owner: $owner, name: $name) {
            mergeCommitAllowed
            squashMergeAllowed
            rebaseMergeAllowed
            viewerDefaultMergeMethod
            pullRequest(number: \(number)) { headRefOid }
          }
        }
        """
    }

    static func pullRequestPendingWorkflows(number: Int) -> String {
        """
        query PullRequestPendingWorkflows($owner: String!, $name: String!) {
          repository(owner: $owner, name: $name) {
            pullRequest(number: \(number)) {
              isCrossRepository
              headRefOid
              commits(last: 1) {
                nodes {
                  commit {
                    checkSuites(first: 50) {
                      nodes {
                        conclusion
                        workflowRun {
                          databaseId
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
        """
    }

    static func focusedPullRequestActors(number: Int) -> String {
        """
        query FocusedPullRequestActors($owner: String!, $name: String!) {
          repository(owner: $owner, name: $name) {
            pullRequest(number: \(number)) {
              author { login __typename avatarUrl(size: 64) }
              reviews(last: 10, states: [CHANGES_REQUESTED]) {
                nodes {
                  author { login __typename avatarUrl(size: 64) }
                }
              }
              timelineItems(last: 20, itemTypes: [REVIEW_REQUESTED_EVENT, ASSIGNED_EVENT]) {
                nodes {
                  __typename
                  ... on ReviewRequestedEvent {
                    actor { login __typename avatarUrl(size: 64) }
                    requestedReviewer {
                      __typename
                      ... on User { login }
                      ... on Team { slug }
                    }
                  }
                  ... on AssignedEvent {
                    actor { login __typename avatarUrl(size: 64) }
                    assignee {
                      __typename
                      ... on User { login }
                    }
                  }
                }
              }
            }
          }
        }
        """
    }

    static func focusedIssueActors(number: Int) -> String {
        """
        query FocusedIssueActors($owner: String!, $name: String!) {
          repository(owner: $owner, name: $name) {
            issue(number: \(number)) {
              author { login __typename avatarUrl(size: 64) }
              body
              timelineItems(last: 20, itemTypes: [ASSIGNED_EVENT]) {
                nodes {
                  __typename
                  ... on AssignedEvent {
                    actor { login __typename avatarUrl(size: 64) }
                    assignee {
                      __typename
                      ... on User { login }
                    }
                  }
                }
              }
            }
          }
        }
        """
    }

    static let repoCopilotCapability = """
        query RepoCopilotCapability($owner: String!, $name: String!) {
          repository(owner: $owner, name: $name) {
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
