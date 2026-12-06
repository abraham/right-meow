import Foundation
import Domain
public import GitHubAPI

/// Programmable, strictly offline `HTTPTransport` for Cucumber vertical-slice scenarios.
public actor ScenarioHTTPTransport: HTTPTransport {
    public struct RecordedCall: Equatable, Sendable {
        public let method: String
        public let path: String
        public let bodyText: String
    }

    private var authoredPRNodes: [String] = []
    private var assignedPRNodes: [String] = []
    private var reviewPRNodes: [String] = []
    private var assignedIssueNodes: [String] = []
    private var mentionedNodes: [String] = []
    private var graphQLErrors: [String] = []
    private var notificationsResponse: HTTPResponse = HTTPResponse(statusCode: 200, body: Data("[]".utf8))
    private var copilotTasksResponse: HTTPResponse = HTTPResponse(statusCode: 200, body: Data(#"{"tasks":[]}"#.utf8))
    private var repoCapabilityJSONByRepo: [String: String] = [:]
    private var customRouteOverrides: [(method: String, pathSuffix: String, response: HTTPResponse)] = []
    private var queuedRoutes: [(method: String, pathSuffix: String, responses: [HTTPResponse])] = []
    private var recordedCalls: [RecordedCall] = []

    // Optional async gate to pause WorkspaceWorkQuery mid-flight (testing SWR isRefreshing state).
    private var holdWorkGate: CheckedContinuation<Void, Never>?
    private var shouldHoldNextWorkRequest = false

    public init() {}

    public func addAuthoredPRNode(_ json: String) { authoredPRNodes.append(json) }
    public func addAssignedPRNode(_ json: String) { assignedPRNodes.append(json) }
    public func addReviewPRNode(_ json: String) { reviewPRNodes.append(json) }
    public func addAssignedIssueNode(_ json: String) { assignedIssueNodes.append(json) }
    public func addMentionedNode(_ json: String) { mentionedNodes.append(json) }
    public func addGraphQLError(_ json: String) { graphQLErrors.append(json) }
    public func setNotificationsResponse(_ response: HTTPResponse) { notificationsResponse = response }
    public func setCopilotTasksResponse(_ response: HTTPResponse) { copilotTasksResponse = response }
    public func setRepoCapability(repoFullName: String, json: String) {
        repoCapabilityJSONByRepo[repoFullName.lowercased()] = json
    }
    public func overrideRoute(method: String, pathSuffix: String, response: HTTPResponse) {
        customRouteOverrides.insert((method.uppercased(), pathSuffix, response), at: 0)
    }

    public func enqueueRoute(method: String, pathSuffix: String, responses: [HTTPResponse]) {
        queuedRoutes.removeAll { $0.method == method.uppercased() && $0.pathSuffix == pathSuffix }
        queuedRoutes.append((method.uppercased(), pathSuffix, responses))
    }

    public func clearWorkNodes() {
        authoredPRNodes.removeAll()
        assignedPRNodes.removeAll()
        reviewPRNodes.removeAll()
        assignedIssueNodes.removeAll()
        mentionedNodes.removeAll()
        graphQLErrors.removeAll()
    }

    public func holdNextWorkQuery() {
        shouldHoldNextWorkRequest = true
    }

    public func releaseHeldWorkQuery() {
        shouldHoldNextWorkRequest = false
        holdWorkGate?.resume()
        holdWorkGate = nil
    }

    public func calls() -> [RecordedCall] {
        recordedCalls
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let bodyText = String(decoding: request.body ?? Data(), as: UTF8.self)
        recordedCalls.append(RecordedCall(method: request.method.uppercased(), path: request.url.path, bodyText: bodyText))

        // 0. Check queued sequential route responses first (e.g. Device Flow polling).
        if let idx = queuedRoutes.firstIndex(where: {
            $0.method == request.method.uppercased() && request.url.path.hasSuffix($0.pathSuffix) && !$0.responses.isEmpty
        }) {
            return queuedRoutes[idx].responses.removeFirst()
        }

        // 1. Check explicit scenario route overrides.
        for override in customRouteOverrides where override.method == request.method.uppercased() && request.url.path.hasSuffix(override.pathSuffix) {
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
                    self.holdWorkGate = cont
                }
            }
            let json = FixtureBuilder.workspaceWorkGraphQLJSON(
                authoredPRs: authoredPRNodes,
                assignedPRs: assignedPRNodes,
                reviewRequestedPRs: reviewPRNodes,
                assignedIssues: assignedIssueNodes,
                mentionedItems: mentionedNodes,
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
                body: Data(#"{"body":"","mergeable":true,"mergeable_state":"clean","head":{"ref":"feature","sha":"abc123"},"base":{"ref":"main","sha":"def456"}}"#.utf8)
            )
        }

        // 6. Default success for write endpoints unless overridden
        if request.method.uppercased() == "PATCH", request.url.path.contains("/notifications/threads/") {
            return HTTPResponse(statusCode: 205)
        }
        if request.method.uppercased() == "POST" || request.method.uppercased() == "PATCH" {
            return HTTPResponse(statusCode: 201, body: Data(#"{"id":"created-1","state":"queued"}"#.utf8))
        }

        return HTTPResponse(statusCode: 404, body: Data(#"{"message":"Unregistered scenario route"}"#.utf8))
    }
}
