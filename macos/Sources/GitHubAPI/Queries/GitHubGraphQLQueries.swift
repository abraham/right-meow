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

    /// Projects (v2) `Status` column per item. Only requested when the token has `read:project`: `projectItems` is
    /// non-null, so without the scope GitHub nulls the whole issue/PR node and the task would vanish from sync.
    private static func projectStatusSelection(_ include: Bool) -> String {
        guard include else { return "" }
        return """

                projectItems(first: 10, includeArchived: false) {
                  nodes {
                    status: fieldValueByName(name: "Status") {
                      ... on ProjectV2ItemFieldSingleSelectValue { name }
                    }
                  }
                }
            """
    }

    /// `mergeStateStatus` makes GitHub evaluate branch protection per PR (~0.4 s each on large repos), so work searches
    /// omit it and resolve it afterwards only for merge-ready candidates (`pullRequestMergeStates`).
    private static func pullRequestWorkSelection(includeProjectStatus: Bool, includeMergeStateStatus: Bool) -> String {
        """
            id
            number
            title
            url
            state
            isDraft
            updatedAt
            additions
            deletions
            repository { name isArchived owner { login } viewerPermission }
            author { login __typename avatarUrl(size: 64) }
            mergeable\(includeMergeStateStatus ? "\n    mergeStateStatus" : "")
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
                  committedDate
                  author { user { login } }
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
                  checkSuites(first: 20) {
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
            reviews(last: 1) {
              nodes { author { login __typename } submittedAt updatedAt }
            }
            reviewThreads(first: 20) {
              nodes { isResolved }
            }
            labels(first: 20) {
              nodes { name }
            }\(projectStatusSelection(includeProjectStatus))
            comments(last: 1) {
              nodes { author { login __typename } updatedAt }
            }
        """
    }

    private static func workNodeFragment(includeProjectStatus: Bool) -> String {
        """
        fragment WorkNodeFields on SearchResultItem {
          __typename
          ... on PullRequest {
        \(pullRequestWorkSelection(includeProjectStatus: includeProjectStatus, includeMergeStateStatus: false))
          }
          ... on Issue {
            number
            title
            url
            state
            updatedAt
            repository { name isArchived owner { login } }
            author { login __typename avatarUrl(size: 64) }
            issueType { name }
            issueDependenciesSummary { blockedBy }
            labels(first: 20) {
              nodes { name }
            }\(projectStatusSelection(includeProjectStatus))
        \(parentChainSelection(depth: 7, indent: "    "))
            comments(last: 1) {
              nodes { author { login __typename } updatedAt }
            }
          }
        }
        """
    }

    /// Targeted single-PR refetch used when an Event Streams notification arrives.
    /// `number` is interpolated (it's an `Int`) because GraphQL variables are string-typed.
    static func singlePullRequest(number: Int, includeProjectStatus: Bool) -> String {
        """
        query SinglePullRequestRefresh($owner: String!, $name: String!) {
          rateLimit { cost remaining resetAt }
          repository(owner: $owner, name: $name) {
            pullRequest(number: \(number)) {
              __typename
        \(pullRequestWorkSelection(includeProjectStatus: includeProjectStatus, includeMergeStateStatus: true))
            }
          }
        }
        """
    }

    /// Nodes per work-search page. PR nodes are expensive on large repos (checks, reviews, mergeability): 25 PRs in a
    /// large org measured 10–11 s (HTTP 502/504 past GitHub's 10 s GraphQL timeout); 10 measured 4–6 s.
    static let workSearchPageSize = 10

    /// PR IDs per `pullRequestMergeStates` request; `mergeStateStatus` costs ~0.5 s per PR on large repos (10 measured
    /// 5.3 s). Few PRs qualify (2 of 21 in a large org), so small batches cost little.
    static let mergeStateBatchSize = 5

    /// Resolves `mergeStateStatus` for specific PRs. IDs are interpolated because request variables are string-typed;
    /// callers must pass only GitHub node IDs (`[A-Za-z0-9_-]`).
    static func pullRequestMergeStates(ids: [String]) -> String {
        let idList = ids.map { "\"\($0)\"" }.joined(separator: ", ")
        return """
            query PullRequestMergeStates {
              rateLimit { cost remaining resetAt }
              nodes(ids: [\(idList)]) {
                ... on PullRequest { id mergeStateStatus }
              }
            }
            """
    }

    /// One page of one work search, under the given alias so a single response DTO decodes every search.
    static func workSearchPage(alias: String, includeProjectStatus: Bool) -> String {
        """
        query WorkspaceWorkSearch($searchQuery: String!, $afterCursor: String) {
          rateLimit { cost remaining resetAt }
          \(alias): search(query: $searchQuery, type: ISSUE, first: \(workSearchPageSize), after: $afterCursor) {
            pageInfo { hasNextPage endCursor }
            nodes { ...WorkNodeFields }
          }
        }
        \(workNodeFragment(includeProjectStatus: includeProjectStatus))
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
