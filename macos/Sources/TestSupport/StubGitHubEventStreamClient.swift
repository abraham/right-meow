package import Domain
package import Foundation
package import GitHubAPI

/// Programmable `GitHubEventStreamProviding` test double for `AppCoreTests` and `--uitesting`.
package actor StubGitHubEventStreamClient: GitHubEventStreamProviding {
    package typealias AvailabilityHandler = @Sendable () async throws -> EventStreamAvailability
    package typealias CreateHandler =
        @Sendable (URL, [GitHubEventType]) async throws -> CreateSubscriptionResult
    package typealias GetHandler = @Sendable (String) async throws -> GitHubEventSubscription
    package typealias ListHandler = @Sendable (Int) async throws -> [GitHubEventSubscription]
    package typealias DeleteHandler = @Sendable (String) async throws -> Void
    package typealias OpenStreamHandler =
        @Sendable (String) async throws -> AsyncThrowingStream<GitHubStreamMessage, any Error>

    private var availabilityHandler: AvailabilityHandler
    private var createHandler: CreateHandler
    private var getHandler: GetHandler
    private var listHandler: ListHandler
    private var deleteHandler: DeleteHandler
    private var openStreamHandler: OpenStreamHandler

    package private(set) var availabilityCallCount = 0
    package private(set) var createdResources: [URL] = []
    package private(set) var deletedSubscriptionIDs: [String] = []
    package private(set) var openedSubscriptionIDs: [String] = []

    package init(
        availabilityHandler: @escaping AvailabilityHandler = { .previewNotEnabled },
        createHandler: @escaping CreateHandler = { url, types in
            let id = "sub-\(url.lastPathComponent)"
            let now = Date()
            return CreateSubscriptionResult(
                subscription: GitHubEventSubscription(
                    id: id,
                    resourceURL: url,
                    eventTypes: types,
                    createdAt: now,
                    expiresAt: now.addingTimeInterval(86_400)
                ),
                wasCreated: true
            )
        },
        getHandler: @escaping GetHandler = { id in
            throw GitHubEventStreamError.subscriptionNotFound(id: id)
        },
        listHandler: @escaping ListHandler = { _ in [] },
        deleteHandler: @escaping DeleteHandler = { _ in },
        openStreamHandler: @escaping OpenStreamHandler = { _ in
            AsyncThrowingStream { continuation in
                continuation.finish()
            }
        }
    ) {
        self.availabilityHandler = availabilityHandler
        self.createHandler = createHandler
        self.getHandler = getHandler
        self.listHandler = listHandler
        self.deleteHandler = deleteHandler
        self.openStreamHandler = openStreamHandler
    }

    package func setAvailabilityHandler(_ handler: @escaping AvailabilityHandler) {
        availabilityHandler = handler
    }

    package func setCreateHandler(_ handler: @escaping CreateHandler) {
        createHandler = handler
    }

    package func setOpenStreamHandler(_ handler: @escaping OpenStreamHandler) {
        openStreamHandler = handler
    }

    package func checkAvailability() async throws -> EventStreamAvailability {
        availabilityCallCount += 1
        return try await availabilityHandler()
    }

    package func createSubscription(resourceURL: URL, eventTypes: [GitHubEventType]) async throws
        -> CreateSubscriptionResult
    {
        createdResources.append(resourceURL)
        return try await createHandler(resourceURL, eventTypes)
    }

    package func getSubscription(id: String) async throws -> GitHubEventSubscription {
        try await getHandler(id)
    }

    package func listSubscriptions(limit: Int) async throws -> [GitHubEventSubscription] {
        try await listHandler(limit)
    }

    package func deleteSubscription(id: String) async throws {
        deletedSubscriptionIDs.append(id)
        try await deleteHandler(id)
    }

    package func openEventStream(subscriptionID: String) async throws
        -> AsyncThrowingStream<GitHubStreamMessage, any Error>
    {
        openedSubscriptionIDs.append(subscriptionID)
        return try await openStreamHandler(subscriptionID)
    }
}
