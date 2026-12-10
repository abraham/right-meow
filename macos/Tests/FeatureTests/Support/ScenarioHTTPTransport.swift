import Domain
import Foundation
package import GitHubAPI

/// Programmable, strictly offline `HTTPTransport` for Cucumber vertical-slice scenarios.
package actor ScenarioHTTPTransport: HTTPTransport {
    package struct RecordedCall: Equatable, Sendable {
        package let method: String
        package let path: String
        package let bodyText: String
    }

    private var authoredPRNodes: [String] = []
    private var assignedPRNodes: [String] = []
    private var reviewPRNodes: [String] = []
    private var assignedIssueNodes: [String] = []
    private var mentionedNodes: [String] = []
    private var namespaceItemNodes: [String] = []
    private var graphQLErrors: [String] = []
    private var notificationsResponse: HTTPResponse = HTTPResponse(statusCode: 200, body: Data("[]".utf8))
    private var copilotTasksResponse: HTTPResponse = HTTPResponse(statusCode: 200, body: Data(#"{"tasks":[]}"#.utf8))
    private var repoCapabilityJSONByRepo: [String: String] = [:]
    private var customRouteOverrides: [(method: String, pathSuffix: String, response: HTTPResponse)] = []
    private var queuedRoutes: [(method: String, pathSuffix: String, responses: [HTTPResponse])] = []
    private var recordedCalls: [RecordedCall] = []

    // Optional async gate to pause work searches mid-flight (testing SWR isRefreshing state). Each sync sends one
    // request per search concurrently, so every held request is parked until release.
    private var heldWorkRequests: [CheckedContinuation<Void, Never>] = []
    private var shouldHoldNextWorkRequest = false

    package init() {}

    package func addAuthoredPRNode(_ json: String) { authoredPRNodes.append(json) }
    package func addAssignedPRNode(_ json: String) { assignedPRNodes.append(json) }
    package func addReviewPRNode(_ json: String) { reviewPRNodes.append(json) }
    package func addAssignedIssueNode(_ json: String) { assignedIssueNodes.append(json) }
    package func addMentionedNode(_ json: String) { mentionedNodes.append(json) }
    package func addNamespaceItemNode(_ json: String) { namespaceItemNodes.append(json) }
    package func addGraphQLError(_ json: String) { graphQLErrors.append(json) }
    package func setNotificationsResponse(_ response: HTTPResponse) { notificationsResponse = response }
    package func setCopilotTasksResponse(_ response: HTTPResponse) { copilotTasksResponse = response }
    package func setRepoCapability(repoFullName: String, json: String) {
        repoCapabilityJSONByRepo[repoFullName.lowercased()] = json
    }
    package func overrideRoute(method: String, pathSuffix: String, response: HTTPResponse) {
        customRouteOverrides.insert((method.uppercased(), pathSuffix, response), at: 0)
    }

    package func enqueueRoute(method: String, pathSuffix: String, responses: [HTTPResponse]) {
        queuedRoutes.removeAll { $0.method == method.uppercased() && $0.pathSuffix == pathSuffix }
        queuedRoutes.append((method.uppercased(), pathSuffix, responses))
    }

    package func clearWorkNodes() {
        authoredPRNodes.removeAll()
        assignedPRNodes.removeAll()
        reviewPRNodes.removeAll()
        assignedIssueNodes.removeAll()
        mentionedNodes.removeAll()
        namespaceItemNodes.removeAll()
        graphQLErrors.removeAll()
    }

    package func holdNextWorkQuery() {
        shouldHoldNextWorkRequest = true
    }

    package func releaseHeldWorkQuery() {
        shouldHoldNextWorkRequest = false
        let held = heldWorkRequests
        heldWorkRequests.removeAll()
        for request in held {
            request.resume()
        }
    }

    package func calls() -> [RecordedCall] {
        recordedCalls
    }

    private func allWorkNodes() -> [String] {
        authoredPRNodes + assignedPRNodes + reviewPRNodes + assignedIssueNodes + mentionedNodes + namespaceItemNodes
    }

    private static func nodeID(of nodeJSON: String) -> String? {
        let object = try? JSONSerialization.jsonObject(with: Data(nodeJSON.utf8)) as? [String: Any]
        return object?["id"] as? String
    }

    private static func requestedNodeIDs(in bodyText: String) -> [String] {
        guard
            let payload = try? JSONSerialization.jsonObject(with: Data(bodyText.utf8)) as? [String: Any],
            let query = payload["query"] as? String,
            let open = query.range(of: "nodes(ids: ["),
            let close = query.range(of: "]", range: open.upperBound..<query.endIndex)
        else { return [] }
        return query[open.upperBound..<close.lowerBound]
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) }
            .filter { !$0.isEmpty }
    }

    package func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let bodyText = String(decoding: request.body ?? Data(), as: UTF8.self)
        recordedCalls.append(
            RecordedCall(method: request.method.uppercased(), path: request.url.path, bodyText: bodyText))

        // 0. Check queued sequential route responses first (e.g. Device Flow polling).
        if let idx = queuedRoutes.firstIndex(where: {
            $0.method == request.method.uppercased() && request.url.path.hasSuffix($0.pathSuffix)
                && !$0.responses.isEmpty
        }) {
            return queuedRoutes[idx].responses.removeFirst()
        }

        // 1. Check explicit scenario route overrides.
        for override in customRouteOverrides
        where override.method == request.method.uppercased() && request.url.path.hasSuffix(override.pathSuffix) {
            return override.response
        }

        // 2. GraphQL endpoint
        if request.method.uppercased() == "POST", request.url.path.hasSuffix("/graphql") {
            if bodyText.contains("RepoCopilotCapability") {
                for (repo, json) in repoCapabilityJSONByRepo {
                    let parts = repo.split(separator: "/")
                    if parts.count == 2 && bodyText.contains(String(parts[1])) {
                        return HTTPResponse(statusCode: 200, body: Data(json.utf8))
                    }
                }
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(FixtureBuilder.repoCopilotCapabilityJSON(copilotAvailable: false).utf8)
                )
            }

            if shouldHoldNextWorkRequest {
                await withCheckedContinuation { cont in
                    self.heldWorkRequests.append(cont)
                }
            }
            // Hydration and merge-state follow-ups look nodes up by ID; discovery and legacy searches get every slice.
            if bodyText.contains("nodes(ids:") {
                let requested = Set(Self.requestedNodeIDs(in: bodyText))
                let nodes = allWorkNodes().filter { Self.nodeID(of: $0).map(requested.contains) ?? false }
                return HTTPResponse(statusCode: 200, body: Data(FixtureBuilder.nodesGraphQLJSON(nodes).utf8))
            }
            let json = FixtureBuilder.workspaceWorkGraphQLJSON(
                authoredPRs: authoredPRNodes,
                assignedPRs: assignedPRNodes,
                reviewRequestedPRs: reviewPRNodes,
                assignedIssues: assignedIssueNodes,
                mentionedItems: mentionedNodes,
                namespaceItems: namespaceItemNodes,
                errors: graphQLErrors
            )
            return HTTPResponse(statusCode: 200, body: Data(json.utf8))
        }

        // 3. Notifications
        if request.method.uppercased() == "GET", request.url.path.hasSuffix("/notifications") {
            return notificationsResponse
        }

        // 4. Copilot tasks
        if request.method.uppercased() == "GET", request.url.path.hasSuffix("/agents/tasks") {
            return copilotTasksResponse
        }

        // 5. Focused PR enrichment defaults
        if request.method.uppercased() == "GET", request.url.path.contains("/check-runs") {
            return HTTPResponse(statusCode: 200, body: Data(#"{"check_runs":[]}"#.utf8))
        }
        if request.method.uppercased() == "GET", request.url.path.hasSuffix("/comments") {
            return HTTPResponse(statusCode: 200, body: Data("[]".utf8))
        }
        if request.method.uppercased() == "GET", request.url.path.contains("/pulls/") {
            return HTTPResponse(
                statusCode: 200,
                body: Data(
                    #"{"body":"","mergeable":true,"mergeable_state":"clean","head":{"ref":"feature","sha":"abc123"},"base":{"ref":"main","sha":"def456"}}"#
                        .utf8)
            )
        }

        // 6. Default success for write endpoints unless overridden
        if request.method.uppercased() == "DELETE", request.url.path.contains("/notifications/threads/") {
            return HTTPResponse(statusCode: 204)
        }
        if request.method.uppercased() == "POST" || request.method.uppercased() == "PATCH" {
            return HTTPResponse(statusCode: 201, body: Data(#"{"id":"created-1","state":"queued"}"#.utf8))
        }

        return HTTPResponse(statusCode: 404, body: Data(#"{"message":"Unregistered scenario route"}"#.utf8))
    }
}
