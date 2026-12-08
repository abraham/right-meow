package import Domain
import Foundation

// MARK: - Conditional REST feeds: GET /notifications and GET /agents/tasks

extension GitHubSyncClient {
    package func fetchNotifications(
        validator: HTTPValidator?
    ) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> {
        assertNotMainThread()
        var components = URLComponents(
            url: await executor.baseURL.appendingPathComponent("notifications"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "all", value: "false"),
            URLQueryItem(name: "participating", value: "false"),
            URLQueryItem(name: "per_page", value: "50"),
        ]
        var nextURL = components.url

        var firstPageHeaders: [String: String] = [:]
        if let lastMod = validator?.lastModified {
            firstPageHeaders["If-Modified-Since"] = lastMod
        }
        if let etag = validator?.etag {
            firstPageHeaders["If-None-Match"] = etag
        }

        var items: [TaskItem] = []
        var pagesFetched = 0
        var updatedValidator: HTTPValidator?
        let currentDate = now()

        while let url = nextURL, pagesFetched < maxRESTPages {
            let headers = pagesFetched == 0 ? firstPageHeaders : [:]
            let response = try await executor.execute(
                method: "GET",
                url: url,
                operation: "GET /notifications",
                additionalHeaders: headers,
                isIdempotentRead: true
            )

            if pagesFetched == 0 && response.statusCode == 304 {
                return .notModified
            }

            if pagesFetched == 0 {
                let etag = GitHubRequestExecutor.headerValue("ETag", in: response.headers)
                let lastModified = GitHubRequestExecutor.headerValue("Last-Modified", in: response.headers)
                let rawPoll = GitHubRequestExecutor.headerValue("X-Poll-Interval", in: response.headers).flatMap(
                    Int.init)
                let pollSeconds = max(rawPoll ?? 60, 60)
                updatedValidator = HTTPValidator(
                    cacheKey: validator?.cacheKey ?? "global|notifications",
                    etag: etag,
                    lastModified: lastModified,
                    pollIntervalSeconds: pollSeconds,
                    fetchedAt: currentDate,
                    nextEligibleAt: currentDate.addingTimeInterval(TimeInterval(pollSeconds))
                )
            }

            let dtos: [NotificationDTO]
            do {
                dtos = try JSONDecoder().decode([NotificationDTO].self, from: response.body)
            } catch {
                throw GitHubAPIError.decoding(
                    endpoint: "GET /notifications",
                    message: GitHubAPIError.describeDecodingError(error)
                )
            }
            items.append(contentsOf: dtos.compactMap(SyncMappers.mapNotification))
            pagesFetched += 1
            nextURL = LinkPagination.nextURL(from: GitHubRequestExecutor.headerValue("Link", in: response.headers))
        }

        return .modified(
            PaginatedItems(items: items, pagesFetched: pagesFetched, isTruncated: nextURL != nil),
            validator: updatedValidator
        )
    }

    // MARK: - REST GET /agents/tasks (Copilot Cloud Agent Sessions)

    package func fetchCopilotTasks(
        scope: WorkspaceScope,
        validator: HTTPValidator?
    ) async throws -> ConditionalResponse<PaginatedItems<TaskItem>> {
        assertNotMainThread()
        let url = await executor.baseURL.appendingPathComponent("agents/tasks")
        var headers: [String: String] = [:]
        if let etag = validator?.etag {
            headers["If-None-Match"] = etag
        }

        let response = try await executor.execute(
            method: "GET",
            url: url,
            operation: "GET /agents/tasks",
            additionalHeaders: headers,
            isIdempotentRead: true
        )

        if response.statusCode == 304 {
            return .notModified
        }

        let decoder = JSONDecoder()
        let rawTasks: [CopilotTaskDTO]
        let firstNonWhitespace = response.body.first { byte in
            byte != 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D
        }
        do {
            if firstNonWhitespace == UInt8(ascii: "[") {
                rawTasks = try decoder.decode([CopilotTaskDTO].self, from: response.body)
            } else {
                rawTasks = try decoder.decode(CopilotTasksEnvelopeDTO.self, from: response.body).tasks
            }
        } catch {
            throw GitHubAPIError.decoding(
                endpoint: "GET /agents/tasks",
                message: GitHubAPIError.describeDecodingError(error)
            )
        }

        let currentDate = now()
        let mapped = rawTasks.compactMap { SyncMappers.mapCopilotTask($0, scope: scope, now: currentDate) }
        let hasActiveSession = mapped.contains { $0.copilotState == .queued || $0.copilotState == .inProgress }
        let ttl: TimeInterval = hasActiveSession ? 15 : 30
        let etag = GitHubRequestExecutor.headerValue("ETag", in: response.headers)
        let newValidator = HTTPValidator(
            cacheKey: validator?.cacheKey ?? "\(scope.scopeKey)|copilot_tasks",
            etag: etag,
            lastModified: GitHubRequestExecutor.headerValue("Last-Modified", in: response.headers),
            pollIntervalSeconds: Int(ttl),
            fetchedAt: currentDate,
            nextEligibleAt: currentDate.addingTimeInterval(ttl)
        )

        return .modified(
            PaginatedItems(items: mapped, pagesFetched: 1, isTruncated: false),
            validator: newValidator
        )
    }
}
