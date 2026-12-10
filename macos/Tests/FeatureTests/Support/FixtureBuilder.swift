import Foundation

/// Fluent, secret-free JSON fixture builders for Cucumber scenarios.
package enum FixtureBuilder {
    package static func graphQLPRNode(
        owner: String,
        repo: String,
        number: Int,
        title: String,
        author: String = "abraham",
        isBot: Bool = false,
        isDraft: Bool = false,
        mergeable: String = "MERGEABLE",
        mergeStateStatus: String = "CLEAN",
        checksState: String = "SUCCESS",
        failingCheckCount: Int = 0,
        reviewDecision: String? = nil,
        directReviewer: String? = nil,
        teamReviewerSlug: String? = nil,
        updatedAt: String = "2026-12-06T11:50:00Z"
    ) -> String {
        let reviewerNodes: [String] = [
            directReviewer.map { user in
                #"{ "requestedReviewer": { "__typename": "User", "login": ""# + user + #"" } }"#
            },
            teamReviewerSlug.map { slug in
                #"{ "requestedReviewer": { "__typename": "Team", "slug": ""# + slug + #"" } }"#
            },
        ].compactMap { $0 }

        let reviewDecisionJSON = reviewDecision.map { "\"\($0)\"" } ?? "null"
        let authorType = isBot ? "Bot" : "User"

        return """
            {
              "__typename": "PullRequest",
              "id": "\(nodeID(prefix: "PR", owner: owner, repo: repo, number: number))",
              "number": \(number),
              "title": "\(escape(title))",
              "url": "https://github.com/\(owner)/\(repo)/pull/\(number)",
              "state": "OPEN",
              "isDraft": \(isDraft ? "true" : "false"),
              "updatedAt": "\(updatedAt)",
              "additions": 200,
              "deletions": 50,
              "repository": { "name": "\(repo)", "owner": { "login": "\(owner)" } },
              "author": { "login": "\(author)", "__typename": "\(authorType)" },
              "mergeable": "\(mergeable)",
              "mergeStateStatus": "\(mergeStateStatus)",
              "reviewDecision": \(reviewDecisionJSON),
              "reviewRequests": { "nodes": [\(reviewerNodes.joined(separator: ","))] },
              "commits": {
                "nodes": [
                  {
                    "commit": {
                      "statusCheckRollup": {
                        "state": "\(checksState)",
                        "contexts": {
                          "checkRunCountsByState": [{ "state": "FAILURE", "count": \(failingCheckCount) }],
                          "statusContextCountsByState": []
                        }
                      }
                    }
                  }
                ]
              },
              "reviewThreads": { "nodes": [] },
              "comments": { "nodes": [] }
            }
            """
    }

    package static func graphQLIssueNode(
        owner: String,
        repo: String,
        number: Int,
        title: String,
        author: String = "sara",
        labels: [String] = [],
        issueType: String? = nil,
        parentChain: [(owner: String, repo: String, number: Int)] = [],
        updatedAt: String = "2026-12-06T11:50:00Z"
    ) -> String {
        let labelNodes = labels.map { #"{ "name": ""# + escape($0) + #"" }"# }.joined(separator: ",")
        let issueTypeJSON = issueType.map { #"{ "name": ""# + escape($0) + #"" }"# } ?? "null"
        let parentJSON = buildParentJSON(parentChain)
        return """
            {
              "__typename": "Issue",
              "id": "\(nodeID(prefix: "I", owner: owner, repo: repo, number: number))",
              "number": \(number),
              "title": "\(escape(title))",
              "url": "https://github.com/\(owner)/\(repo)/issues/\(number)",
              "state": "OPEN",
              "updatedAt": "\(updatedAt)",
              "repository": { "name": "\(repo)", "owner": { "login": "\(owner)" } },
              "author": { "login": "\(author)", "__typename": "User" },
              "issueType": \(issueTypeJSON),
              "labels": { "nodes": [\(labelNodes)] },
              "parent": \(parentJSON),
              "comments": { "nodes": [] }
            }
            """
    }

    /// Deterministic stand-in for GitHub's opaque node ID, so discovery and `nodes(ids:)` hydration line up.
    private static func nodeID(prefix: String, owner: String, repo: String, number: Int) -> String {
        "\(prefix)_\(owner)_\(repo)_\(number)".replacingOccurrences(of: ".", with: "-")
    }

    private static func buildParentJSON(_ chain: [(owner: String, repo: String, number: Int)]) -> String {
        guard let first = chain.first else { return "null" }
        let rest = buildParentJSON(Array(chain.dropFirst()))
        return """
            { "number": \(first.number), "repository": { "name": "\(first.repo)", "owner": { "login": "\(first.owner)" } }, "parent": \(rest) }
            """
    }

    package static func workspaceWorkGraphQLJSON(
        authoredPRs: [String] = [],
        assignedPRs: [String] = [],
        reviewRequestedPRs: [String] = [],
        assignedIssues: [String] = [],
        mentionedItems: [String] = [],
        namespaceItems: [String] = [],
        errors: [String] = []
    ) -> String {
        let errorsFragment = errors.isEmpty ? "" : ", \"errors\": [\(errors.joined(separator: ","))]"
        return """
            {
              "data": {
                "rateLimit": { "cost": 2, "remaining": 4998, "resetAt": "2026-12-06T13:00:00Z" },
                "authoredPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [\(authoredPRs.joined(separator: ","))] },
                "assignedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [\(assignedPRs.joined(separator: ","))] },
                "reviewRequestedPRs": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [\(reviewRequestedPRs.joined(separator: ","))] },
                "assignedIssues": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [\(assignedIssues.joined(separator: ","))] },
                "mentionedItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [\(mentionedItems.joined(separator: ","))] },
                "namespaceItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [\(namespaceItems.joined(separator: ","))] }
              }\(errorsFragment)
            }
            """
    }

    package static func nodesGraphQLJSON(_ nodes: [String]) -> String {
        """
        {
          "data": {
            "rateLimit": { "cost": 1, "remaining": 4997, "resetAt": "2026-12-06T13:00:00Z" },
            "nodes": [\(nodes.joined(separator: ","))]
          }
        }
        """
    }

    package static func copilotTasksEnvelopeJSON(tasks: [String]) -> String {
        "{\"tasks\":[\(tasks.joined(separator: ","))]}"
    }

    package static func copilotTaskJSON(
        id: String,
        owner: String,
        repo: String,
        name: String,
        state: String,
        linkedPRNumber: Int? = nil,
        updatedAt: String = "2026-12-06T11:55:00Z"
    ) -> String {
        let artifact =
            linkedPRNumber.map { num in
                "{\"provider\":\"github\",\"type\":\"pull\",\"data\":{\"id\":\(num)}}"
            } ?? ""
        return """
            {
              "id": "\(id)",
              "name": "\(escape(name))",
              "state": "\(state)",
              "html_url": "https://github.com/\(owner)/\(repo)/copilot/tasks/\(id)",
              "artifacts": [\(artifact)],
              "updated_at": "\(updatedAt)"
            }
            """
    }

    package static func repoCopilotCapabilityJSON(
        copilotAvailable: Bool,
        defaultBranch: String = "main",
        customAgents: [String] = []
    ) -> String {
        let actors =
            copilotAvailable
            ? #"{"login":"copilot-swe-agent","__typename":"Bot","id":"BOT_COPILOT"}"#
            : #"{"login":"abraham","__typename":"User"}"#
        let entries = customAgents.map { slug in "{\"name\":\"\(slug).agent.md\"}" }.joined(separator: ",")
        return """
            {
              "data": {
                "repository": {
                  "id": "R_1",
                  "defaultBranchRef": { "name": "\(defaultBranch)" },
                  "suggestedActors": { "nodes": [\(actors)] },
                  "customAgentsTree": { "entries": [\(entries)] }
                }
              }
            }
            """
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
