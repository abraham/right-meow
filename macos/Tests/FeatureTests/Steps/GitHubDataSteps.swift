import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage

enum GitHubDataSteps {
    static func register(into registry: StepRegistry) {
        registry.register(#""([^"]+)" contains an open repository issue #(\d+) "([^"]+)" opened by "([^"]+)""#) {
            world, match in
            let (owner, repo) = AuthSteps.defaultRepo(for: match[0])
            let num = Int(match[1])!
            await world.transport.addNamespaceItemNode(
                FixtureBuilder.graphQLIssueNode(
                    owner: owner, repo: repo, number: num, title: match[2], author: match[3])
            )
        }

        registry.register(#""([^"]+)" contains an open repository PR #(\d+) "([^"]+)" opened by "([^"]+)""#) {
            world, match in
            let (owner, repo) = AuthSteps.defaultRepo(for: match[0])
            let num = Int(match[1])!
            await world.transport.addNamespaceItemNode(
                FixtureBuilder.graphQLPRNode(owner: owner, repo: repo, number: num, title: match[2], author: match[3])
            )
        }

        registry.register(#""([^"]+)" contains an open assigned issue #(\d+) "([^"]+)""#) { world, match in
            let (owner, repo) = AuthSteps.defaultRepo(for: match[0])
            let num = Int(match[1])!
            await world.transport.addAssignedIssueNode(
                FixtureBuilder.graphQLIssueNode(owner: owner, repo: repo, number: num, title: match[2])
            )
        }

        registry.register(
            #""([^"]+)" contains an open assigned epic issue #(\d+) "([^"]+)" with (label|type) "([^"]+)""#
        ) {
            world, match in
            let (owner, repo) = AuthSteps.defaultRepo(for: match[0])
            let num = Int(match[1])!
            let isLabel = match[3] == "label"
            await world.transport.addAssignedIssueNode(
                FixtureBuilder.graphQLIssueNode(
                    owner: owner,
                    repo: repo,
                    number: num,
                    title: match[2],
                    labels: isLabel ? [match[4]] : [],
                    issueType: isLabel ? nil : match[4]
                )
            )
        }

        registry.register(#""([^"]+)" contains an open assigned sub-issue #(\d+) "([^"]+)" under issue #(\d+)"#) {
            world, match in
            let (owner, repo) = AuthSteps.defaultRepo(for: match[0])
            let num = Int(match[1])!
            let parentNum = Int(match[3])!
            await world.transport.addAssignedIssueNode(
                FixtureBuilder.graphQLIssueNode(
                    owner: owner,
                    repo: repo,
                    number: num,
                    title: match[2],
                    parentChain: [(owner: owner, repo: repo, number: parentNum)]
                )
            )
        }

        registry.register(#"organization "([^"]+)" contains an open assigned issue #(\d+) "([^"]+)""#) { world, match in
            let owner = match[0]
            let num = Int(match[1])!
            await world.transport.addAssignedIssueNode(
                FixtureBuilder.graphQLIssueNode(owner: owner, repo: "api", number: num, title: match[2])
            )
        }

        registry.register(
            #"(?:organization )?"([^"]+)" contains an authored PR #(\d+) "([^"]+)" with a merge conflict"#
        ) { world, match in
            let (owner, repo) = AuthSteps.defaultRepo(for: match[0])
            let num = Int(match[1])!
            await world.transport.addAuthoredPRNode(
                FixtureBuilder.graphQLPRNode(
                    owner: owner,
                    repo: repo,
                    number: num,
                    title: match[2],
                    mergeable: "CONFLICTING",
                    mergeStateStatus: "DIRTY"
                )
            )
        }

        registry.register(
            #"(?:organization )?"([^"]+)" contains an authored PR #(\d+) "([^"]+)" with (\d+) failing CI checks"#
        ) { world, match in
            let (owner, repo) = AuthSteps.defaultRepo(for: match[0])
            let num = Int(match[1])!
            let failCount = Int(match[3])!
            await world.transport.addAuthoredPRNode(
                FixtureBuilder.graphQLPRNode(
                    owner: owner,
                    repo: repo,
                    number: num,
                    title: match[2],
                    checksState: "FAILURE",
                    failingCheckCount: failCount
                )
            )
        }

        registry.register(
            #"(?:organization )?"([^"]+)" contains an authored PR #(\d+) "([^"]+)" with changes requested"#
        ) { world, match in
            let (owner, repo) = AuthSteps.defaultRepo(for: match[0])
            let num = Int(match[1])!
            await world.transport.addAuthoredPRNode(
                FixtureBuilder.graphQLPRNode(
                    owner: owner,
                    repo: repo,
                    number: num,
                    title: match[2],
                    reviewDecision: "CHANGES_REQUESTED"
                )
            )
        }

        registry.register(#"(?:organization )?"([^"]+)" contains a direct review request PR #(\d+) "([^"]+)""#) {
            world, match in
            let (owner, repo) = AuthSteps.defaultRepo(for: match[0])
            let num = Int(match[1])!
            await world.transport.addReviewPRNode(
                FixtureBuilder.graphQLPRNode(
                    owner: owner,
                    repo: repo,
                    number: num,
                    title: match[2],
                    author: "sara",
                    directReviewer: "abraham"
                )
            )
        }

        registry.register(
            #""([^"]+)" contains a Copilot cloud agent session "([^"]+)" in state "([^"]+)" linked to PR #(\d+)"#
        ) { world, match in
            let (owner, repo) = AuthSteps.defaultRepo(for: match[0])
            let taskID = match[1]
            let state = match[2]
            let prNum = Int(match[3])!
            let json = FixtureBuilder.copilotTasksEnvelopeJSON(tasks: [
                FixtureBuilder.copilotTaskJSON(
                    id: taskID,
                    owner: owner,
                    repo: repo,
                    name: "Copilot task \(taskID)",
                    state: state,
                    linkedPRNumber: prNum
                )
            ])
            await world.transport.setCopilotTasksResponse(HTTPResponse(statusCode: 200, body: Data(json.utf8)))
        }

        registry.register(#""([^"]+)" has an unread mention notification "([^"]+)" for PR #(\d+)"#) { world, match in
            let (owner, repo) = AuthSteps.defaultRepo(for: match[0])
            let threadID = match[1]
            let prNum = Int(match[2])!
            let json = """
                [
                  {
                    "id": "\(threadID)",
                    "reason": "mention",
                    "unread": true,
                    "updated_at": "2026-12-06T11:55:00Z",
                    "subject": {
                      "title": "PR #\(prNum)",
                      "url": "https://api.github.com/repos/\(owner)/\(repo)/pulls/\(prNum)",
                      "type": "PullRequest"
                    },
                    "repository": { "name": "\(repo)", "owner": { "login": "\(owner)" } }
                  }
                ]
                """
            await world.transport.setNotificationsResponse(HTTPResponse(statusCode: 200, body: Data(json.utf8)))
        }

        registry.register(#""([^"]+)" has a standalone unread notification "([^"]+)" titled "([^"]+)""#) {
            world, match in
            let (owner, repo) = AuthSteps.defaultRepo(for: match[0])
            let threadID = match[1]
            let title = match[2]
            let json = """
                [
                  {
                    "id": "\(threadID)",
                    "reason": "comment",
                    "unread": true,
                    "updated_at": "2026-12-06T11:55:00Z",
                    "subject": { "title": "\(title)", "url": null, "type": "Discussion" },
                    "repository": {
                      "name": "\(repo)",
                      "html_url": "https://github.com/\(owner)/\(repo)",
                      "owner": { "login": "\(owner)" }
                    }
                  }
                ]
                """
            await world.transport.setNotificationsResponse(HTTPResponse(statusCode: 200, body: Data(json.utf8)))
        }

        registry.register(#""([^"]+)" has cached issue #(\d+) in local storage"#) { world, match in
            let scope = AuthSteps.resolveScope(match[0], currentLogin: "abraham")
            let (owner, repo) = AuthSteps.defaultRepo(for: match[0])
            let num = Int(match[1])!
            let item = TaskItem(
                canonicalID: TaskCanonicalID("issue:\(owner.lowercased())/\(repo.lowercased())#\(num)"),
                repoOwner: owner,
                repoName: repo,
                kind: .issue,
                number: num,
                title: "Cached issue #\(num)",
                url: URL(string: "https://github.com/\(owner)/\(repo)/issues/\(num)")!,
                authorLogin: "sara",
                sources: [.assignedIssue],
                updatedAt: world.clock.now().addingTimeInterval(-300)
            )
            try await world.cacheDB.applySourceSync(
                accountLogin: "abraham",
                scope: scope,
                sourceKind: .assignedIssue,
                items: [item],
                syncMeta: SourceSyncMetadata(attemptedAt: world.clock.now(), succeededAt: world.clock.now())
            )
        }

        registry.register(#""([^"]+)" has a snoozed issue #(\d+) "([^"]+)" for (\d+) hours"#) { world, match in
            let scope = AuthSteps.resolveScope(match[0], currentLogin: "abraham")
            let (owner, repo) = AuthSteps.defaultRepo(for: match[0])
            let num = Int(match[1])!
            let hours = Double(match[3])!
            try await world.userDB.snooze(
                canonicalID: TaskCanonicalID("issue:\(owner.lowercased())/\(repo.lowercased())#\(num)"),
                scope: scope,
                title: match[2],
                until: world.clock.now().addingTimeInterval(hours * 3_600),
                now: world.clock.now()
            )
        }

        registry.register(#"the GitHub API is held in flight for "([^"]+)""#) { world, _ in
            await world.transport.holdNextWorkQuery()
        }

        registry.register(#"the GitHub API finishes responding"#) { world, _ in
            await world.transport.releaseHeldWorkQuery()
            await world.container.waitForWorkspaceSync()
        }

        registry.register(#"the GitHub notifications endpoint returns HTTP 403 rate limited"#) { world, _ in
            await world.transport.setNotificationsResponse(
                HTTPResponse(
                    statusCode: 403,
                    headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1796560440"],
                    body: Data(#"{"message":"API rate limit exceeded"}"#.utf8)
                )
            )
        }

        registry.register(#"all GitHub endpoints require SAML SSO for "([^"]+)" at "([^"]+)""#) { world, match in
            let url = match[1]
            let ssoResponse = HTTPResponse(
                statusCode: 403,
                headers: ["X-GitHub-SSO": "required; url=\(url)"],
                body: Data(#"{"message":"Resource protected by organization SAML enforcement."}"#.utf8)
            )
            await world.transport.overrideRoute(method: "POST", pathSuffix: "/graphql", response: ssoResponse)
            await world.transport.setNotificationsResponse(ssoResponse)
            await world.transport.setCopilotTasksResponse(ssoResponse)
        }

        registry.register(#"submitting a PR review for PR #(\d+) returns HTTP 422 "([^"]+)""#) { world, match in
            let prNum = Int(match[0])!
            let message = match[1]
            await world.transport.overrideRoute(
                method: "POST",
                pathSuffix: "/pulls/\(prNum)/reviews",
                response: HTTPResponse(statusCode: 422, body: Data(#"{"message":"\#(message)"}"#.utf8))
            )
        }
    }
}
