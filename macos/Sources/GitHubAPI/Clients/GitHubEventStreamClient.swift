package import Domain
package import Foundation

/// Client for the GitHub Event Subscriptions / Event Streams REST + SSE API (`https://api.github.com/event-subscriptions`).
package actor GitHubEventStreamClient: GitHubEventStreamProviding {
    private static let maxPerPage = 100
    private static let maxErrorBodyBytes = 64 * 1024
    private static let streamEndEventName = "github.stream.end"
    private static let previewNotEnabledResource = "EventSubscription"
    private static let previewNotEnabledCode = "not_enabled"
    private static let previewNotEnabledMessage = "event subscriptions are not enabled for this account"

    private let executor: GitHubRequestExecutor
    private let maxLineBytes: Int
    private let maxFrameBytes: Int

    package init(
        executor: GitHubRequestExecutor,
        maxLineBytes: Int = SSEFrameParser.defaultMaxLineBytes,
        maxFrameBytes: Int = SSEFrameParser.defaultMaxFrameBytes
    ) {
        self.executor = executor
        self.maxLineBytes = maxLineBytes
        self.maxFrameBytes = maxFrameBytes
    }

    /// Event Streams is currently available only on github.com (`api.github.com`).
    package static func isSupportedAPIHost(_ baseURL: URL) -> Bool {
        baseURL.host?.lowercased() == "api.github.com"
    }

    package func checkAvailability() async throws -> EventStreamAvailability {
        assertNotMainThread()
        let baseURL = await executor.baseURL
        guard Self.isSupportedAPIHost(baseURL) else {
            return .unsupportedHost
        }

        var components = URLComponents(
            url: baseURL.appendingPathComponent("event-subscriptions"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [URLQueryItem(name: "per_page", value: "1")]
        guard let url = components.url else {
            return .unsupportedHost
        }

        let response = try await executor.sendAuthenticated(
            method: "GET",
            url: url,
            operation: "GET /event-subscriptions (probe)"
        )
        switch response.statusCode {
        case 200..<300:
            return .available
        case 403:
            let errorBody = GitHubRequestExecutor.decodeRESTErrorBody(from: response.body)
            if Self.isPreviewNotEnabled(errorBody) {
                return .previewNotEnabled
            }
            try await Self.throwMappedError(
                response: response, path: "GET /event-subscriptions", subscriptionID: nil, executor: executor)
            return .previewNotEnabled
        case 404:
            return .unsupportedHost
        default:
            try await Self.throwMappedError(
                response: response, path: "GET /event-subscriptions", subscriptionID: nil, executor: executor)
            return .unknown
        }
    }

    package func createSubscription(
        resourceURL: URL,
        eventTypes: [GitHubEventType]
    ) async throws -> CreateSubscriptionResult {
        assertNotMainThread()
        let baseURL = try await requireSupportedBaseURL()
        let normalizedTypes = Self.normalizeEventTypes(eventTypes)
        guard !normalizedTypes.isEmpty else {
            throw GitHubEventStreamError.invalidSubscriptionRequest(
                message: "At least one event type is required.",
                details: []
            )
        }

        let payload = CreateSubscriptionRequestDTO(
            resourceURL: resourceURL.absoluteString,
            eventTypes: normalizedTypes
        )
        let body = try JSONEncoder().encode(payload)
        let url = baseURL.appendingPathComponent("event-subscriptions")
        let response = try await executor.sendAuthenticated(
            method: "POST",
            url: url,
            operation: "POST /event-subscriptions",
            body: body
        )

        guard (200..<300).contains(response.statusCode) else {
            try await Self.throwMappedCreateError(response: response, executor: executor)
            throw GitHubAPIError.serverError(statusCode: response.statusCode, message: nil)
        }

        let dto = try Self.decodeSubscription(from: response.body, endpoint: "POST /event-subscriptions")
        return CreateSubscriptionResult(
            subscription: try dto.toDomain(),
            wasCreated: response.statusCode == 201
        )
    }

    package func getSubscription(id: String) async throws -> GitHubEventSubscription {
        assertNotMainThread()
        let baseURL = try await requireSupportedBaseURL()
        let url = baseURL.appendingPathComponent("event-subscriptions").appendingPathComponent(id)
        let response = try await executor.sendAuthenticated(
            method: "GET",
            url: url,
            operation: "GET /event-subscriptions/{id}"
        )
        guard (200..<300).contains(response.statusCode) else {
            try await Self.throwMappedError(
                response: response,
                path: "GET /event-subscriptions/\(id)",
                subscriptionID: id,
                executor: executor
            )
            throw GitHubAPIError.serverError(statusCode: response.statusCode, message: nil)
        }
        let dto = try Self.decodeSubscription(from: response.body, endpoint: "GET /event-subscriptions/{id}")
        return try dto.toDomain()
    }

    package func listSubscriptions(limit: Int = 100) async throws -> [GitHubEventSubscription] {
        assertNotMainThread()
        let baseURL = try await requireSupportedBaseURL()
        guard limit > 0 else { return [] }

        var components = URLComponents(
            url: baseURL.appendingPathComponent("event-subscriptions"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [URLQueryItem(name: "per_page", value: String(min(limit, Self.maxPerPage)))]

        var collected: [GitHubEventSubscription] = []
        var nextURL: URL? = components.url

        while let url = nextURL, collected.count < limit {
            let response = try await executor.sendAuthenticated(
                method: "GET",
                url: url,
                operation: "GET /event-subscriptions"
            )
            guard (200..<300).contains(response.statusCode) else {
                try await Self.throwMappedError(
                    response: response,
                    path: "GET /event-subscriptions",
                    subscriptionID: nil,
                    executor: executor
                )
                throw GitHubAPIError.serverError(statusCode: response.statusCode, message: nil)
            }

            let page: EventSubscriptionListDTO
            do {
                page = try JSONDecoder().decode(EventSubscriptionListDTO.self, from: response.body)
            } catch {
                throw GitHubAPIError.decoding(
                    endpoint: "GET /event-subscriptions",
                    message: GitHubAPIError.describeDecodingError(error)
                )
            }

            if page.subscriptions.isEmpty {
                break
            }
            for item in page.subscriptions {
                collected.append(try item.toDomain())
            }
            nextURL = LinkPagination.nextURL(
                from: GitHubRequestExecutor.headerValue("Link", in: response.headers)
            )
        }

        return Array(collected.prefix(limit))
    }

    package func deleteSubscription(id: String) async throws {
        assertNotMainThread()
        let baseURL = try await requireSupportedBaseURL()
        let url = baseURL.appendingPathComponent("event-subscriptions").appendingPathComponent(id)
        let response = try await executor.sendAuthenticated(
            method: "DELETE",
            url: url,
            operation: "DELETE /event-subscriptions/{id}"
        )
        guard (200..<300).contains(response.statusCode) else {
            try await Self.throwMappedError(
                response: response,
                path: "DELETE /event-subscriptions/\(id)",
                subscriptionID: id,
                executor: executor
            )
            return
        }
    }

    package func openEventStream(subscriptionID: String) async throws
        -> AsyncThrowingStream<GitHubStreamMessage, any Error>
    {
        assertNotMainThread()
        let baseURL = try await requireSupportedBaseURL()
        let url =
            baseURL
            .appendingPathComponent("event-subscriptions")
            .appendingPathComponent(subscriptionID)
            .appendingPathComponent("events")

        let streamResponse = try await executor.openAuthenticatedStream(
            method: "GET",
            url: url,
            operation: "GET /event-subscriptions/{id}/events",
            additionalHeaders: ["Accept": "text/event-stream"]
        )

        guard (200..<300).contains(streamResponse.statusCode) else {
            defer { streamResponse.cancel() }
            let body = try await Self.readBoundedData(from: streamResponse.chunks, maxBytes: Self.maxErrorBodyBytes)
            let httpResponse = HTTPResponse(
                statusCode: streamResponse.statusCode,
                headers: streamResponse.headers,
                body: body
            )
            try await Self.throwMappedError(
                response: httpResponse,
                path: "GET /event-subscriptions/\(subscriptionID)/events",
                subscriptionID: subscriptionID,
                executor: executor
            )
            throw GitHubAPIError.serverError(statusCode: streamResponse.statusCode, message: nil)
        }

        let contentType = GitHubRequestExecutor.headerValue("Content-Type", in: streamResponse.headers)
        guard Self.isEventStreamContentType(contentType) else {
            streamResponse.cancel()
            throw GitHubEventStreamError.unexpectedContentType(contentType)
        }

        let maxLineBytes = self.maxLineBytes
        let maxFrameBytes = self.maxFrameBytes
        return AsyncThrowingStream(bufferingPolicy: .bufferingOldest(64)) { continuation in
            let task = Task {
                var parser = SSEFrameParser(maxLineBytes: maxLineBytes, maxFrameBytes: maxFrameBytes)
                let decoder = JSONDecoder()
                do {
                    for try await chunk in streamResponse.chunks {
                        let items = try parser.feed(chunk)
                        for item in items {
                            switch item {
                            case .comment:
                                continuation.yield(.heartbeat)
                            case .frame(let frame):
                                if frame.event == Self.streamEndEventName {
                                    let end = try Self.decodeStreamEnd(from: frame.data, decoder: decoder)
                                    continuation.yield(.streamEnd(end))
                                    continuation.finish()
                                    streamResponse.cancel()
                                    return
                                }
                                if let event = Self.decodeCloudEvent(from: frame, decoder: decoder) {
                                    continuation.yield(.event(event))
                                }
                            }
                        }
                    }
                    parser.finish()
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                streamResponse.cancel()
            }
        }
    }

    // MARK: - Helpers

    private func requireSupportedBaseURL() async throws -> URL {
        let baseURL = await executor.baseURL
        guard Self.isSupportedAPIHost(baseURL) else {
            throw GitHubEventStreamError.unsupportedHost(host: baseURL.host ?? baseURL.absoluteString)
        }
        return baseURL
    }

    private static func normalizeEventTypes(_ eventTypes: [GitHubEventType]) -> [String] {
        var seen: Set<String> = []
        var normalized: [String] = []
        for type in eventTypes {
            let wire = type.apiValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wire.isEmpty, seen.insert(wire).inserted else { continue }
            normalized.append(wire)
        }
        return normalized
    }

    private static func isEventStreamContentType(_ header: String?) -> Bool {
        guard let header else { return false }
        let mediaType =
            header
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return mediaType == "text/event-stream"
    }

    private static func isPreviewNotEnabled(_ errorBody: RESTErrorBodyDTO?) -> Bool {
        guard let errorBody else { return false }
        if let items = errorBody.errors {
            for item in items
            where item.resource == previewNotEnabledResource && item.code == previewNotEnabledCode {
                return true
            }
        }
        return errorBody.message?.lowercased().contains(previewNotEnabledMessage) ?? false
    }

    private static func decodeSubscription(from data: Data, endpoint: String) throws -> EventSubscriptionDTO {
        do {
            return try JSONDecoder().decode(EventSubscriptionDTO.self, from: data)
        } catch {
            throw GitHubAPIError.decoding(
                endpoint: endpoint,
                message: GitHubAPIError.describeDecodingError(error)
            )
        }
    }

    private static func decodeStreamEnd(from data: String, decoder: JSONDecoder) throws -> GitHubStreamEnd {
        do {
            let dto = try decoder.decode(StreamEndDTO.self, from: Data(data.utf8))
            return GitHubStreamEnd(outcome: dto.outcome, reason: dto.reason)
        } catch {
            throw GitHubAPIError.decoding(
                endpoint: "SSE \(streamEndEventName)",
                message: GitHubAPIError.describeDecodingError(error)
            )
        }
    }

    /// Decodes a CloudEvent frame; malformed JSON frames are skipped cleanly so one bad payload
    /// never tears down a healthy SSE stream.
    private static func decodeCloudEvent(from frame: SSEFrame, decoder: JSONDecoder) -> GitHubCloudEvent? {
        guard let dto = try? decoder.decode(CloudEventDTO.self, from: Data(frame.data.utf8)) else {
            return nil
        }
        let rawType =
            if let dtoType = dto.type, !dtoType.isEmpty {
                dtoType
            } else {
                frame.event
            }
        let eventID =
            if let dtoID = dto.id, !dtoID.isEmpty {
                dtoID
            } else {
                frame.id
            }
        return GitHubCloudEvent(
            id: eventID,
            type: GitHubEventType(apiValue: rawType),
            rawType: rawType,
            time: SyncMappers.parseISO8601(dto.time),
            apiURL: dto.data?.apiURL.flatMap(URL.init(string:)),
            conclusion: dto.data?.conclusion
        )
    }

    private static func readBoundedData(
        from chunks: AsyncThrowingStream<Data, any Error>,
        maxBytes: Int
    ) async throws -> Data {
        var data = Data()
        for try await chunk in chunks {
            let remaining = maxBytes - data.count
            guard remaining > 0 else { break }
            data.append(chunk.prefix(remaining))
        }
        return data
    }

    private static func throwMappedCreateError(
        response: HTTPResponse,
        executor: GitHubRequestExecutor
    ) async throws {
        let now = await executor.currentDate()
        let body = GitHubRequestExecutor.decodeRESTErrorBody(from: response.body)
        let message = body?.message ?? "HTTP \(response.statusCode)"

        switch response.statusCode {
        case 403 where isPreviewNotEnabled(body):
            throw GitHubEventStreamError.previewNotEnabled(message: message)
        case 422:
            let details = body?.formattedDetails ?? []
            if !details.isEmpty {
                throw GitHubEventStreamError.invalidSubscriptionRequest(message: message, details: details)
            }
            throw GitHubEventStreamError.subscriptionLimitReached(message: message)
        case 500...599:
            let retryAfter = GitHubRequestExecutor.parseRetryAfterSeconds(headers: response.headers, now: now)
            throw GitHubEventStreamError.retryableServerError(
                statusCode: response.statusCode,
                retryAfterSeconds: retryAfter,
                message: message
            )
        default:
            try GitHubRequestExecutor.throwIfHTTPFailure(response, path: "POST /event-subscriptions", now: now)
        }
    }

    private static func throwMappedError(
        response: HTTPResponse,
        path: String,
        subscriptionID: String?,
        executor: GitHubRequestExecutor
    ) async throws {
        let now = await executor.currentDate()
        let body = GitHubRequestExecutor.decodeRESTErrorBody(from: response.body)
        let message = body?.message ?? "HTTP \(response.statusCode)"

        switch response.statusCode {
        case 403 where isPreviewNotEnabled(body):
            throw GitHubEventStreamError.previewNotEnabled(message: message)
        case 404 where subscriptionID != nil:
            throw GitHubEventStreamError.subscriptionNotFound(id: subscriptionID!)
        case 500...599:
            let retryAfter = GitHubRequestExecutor.parseRetryAfterSeconds(headers: response.headers, now: now)
            throw GitHubEventStreamError.retryableServerError(
                statusCode: response.statusCode,
                retryAfterSeconds: retryAfter,
                message: message
            )
        default:
            try GitHubRequestExecutor.throwIfHTTPFailure(response, path: path, now: now)
        }
    }
}
