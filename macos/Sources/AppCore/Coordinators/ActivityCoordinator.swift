package import Domain
import Foundation
package import GitHubAPI
package import Storage

/// Centralizes operational telemetry into the bounded redacted `ActivityLogStore`
/// and drives the toggleable Activity Log sidebar with lazy emission when collapsed.
package actor ActivityCoordinator {
    package typealias Observer = @Sendable (ActivityLogCoreState) async -> Void

    private let activityLogStore: any ActivityLogStore
    private let preferencesStore: any PreferencesStore
    private let clipboardCopier: any ClipboardCopying
    private let maxEntries: Int
    private var observer: Observer

    private var isVisible: Bool = false
    private var filter: ActivityFilter = .all
    private var totalEntryCount: Int = 0
    private var warningOrErrorCount: Int = 0

    package init(
        activityLogStore: any ActivityLogStore,
        preferencesStore: any PreferencesStore,
        clipboardCopier: any ClipboardCopying,
        maxEntries: Int = 500,
        observer: @escaping Observer = { _ in }
    ) {
        self.activityLogStore = activityLogStore
        self.preferencesStore = preferencesStore
        self.clipboardCopier = clipboardCopier
        self.maxEntries = maxEntries
        self.observer = observer
    }

    package func setObserver(_ observer: @escaping Observer) {
        self.observer = observer
    }

    package func bootstrap(isVisible: Bool) async -> ActivityLogCoreState {
        assertNotMainThread()
        self.isVisible = isVisible
        let state = await loadState()
        await observer(state)
        return state
    }

    /// Re-reads entries and counts from the store without emitting. Other coordinators append entries directly to
    /// `ActivityLogStore`, so `AppContainer` calls this to pick them up alongside its own state changes.
    package func reloadedState() async -> ActivityLogCoreState {
        assertNotMainThread()
        return await loadState()
    }

    package func record(_ entry: ActivityEntry) async {
        assertNotMainThread()
        await activityLogStore.append(entry)
        totalEntryCount = min(totalEntryCount + 1, maxEntries)
        let isWarningOrError = entry.outcome == .warning || entry.outcome == .error
        if isWarningOrError {
            warningOrErrorCount = min(warningOrErrorCount + 1, maxEntries)
        }

        // Lazy emission: when collapsed, skip emitting full lists for routine `.ok` entries.
        if !isVisible {
            if isWarningOrError {
                await observer(
                    ActivityLogCoreState(
                        isVisible: false,
                        filter: filter,
                        entries: [],
                        totalEntryCount: totalEntryCount,
                        warningOrErrorCount: warningOrErrorCount,
                        maxEntries: maxEntries
                    )
                )
            }
            return
        }

        await emitVisibleSnapshot()
    }

    package func recordAPITrace(_ trace: APITraceEvent) async {
        assertNotMainThread()
        let outcome: ActivityOutcome
        if let code = trace.statusCode {
            if code >= 500 || code == 401 || code == 422 {
                outcome = .error
            } else if code >= 400 {
                outcome = .warning
            } else {
                outcome = .ok
            }
        } else {
            outcome = .error
        }

        let redactedError = trace.errorSummary.map(SecretRedactor.redact)
        let summary: String
        if trace.wasNotModified {
            summary = "\(trace.operation) (304 Not Modified)"
        } else if let error = redactedError {
            summary = "\(trace.operation) (\(error))"
        } else if let detail = trace.detail {
            summary = "\(trace.operation) (\(detail))"
        } else {
            summary = trace.operation
        }

        await record(
            ActivityEntry(
                timestamp: trace.timestamp,
                category: .api,
                summary: summary,
                endpointOrAction: trace.operation,
                httpStatus: trace.statusCode,
                durationMilliseconds: trace.durationMilliseconds,
                outcome: outcome,
                redactedDetails: redactedError,
                webURL: GitHubWebLinks.webURL(forOperation: trace.operation)
            )
        )
    }

    package func toggleSidebar() async {
        assertNotMainThread()
        await setVisible(!isVisible)
    }

    package func setVisible(_ visible: Bool) async {
        assertNotMainThread()
        isVisible = visible
        _ = await preferencesStore.update { $0.sidebarVisible = visible }
        if isVisible {
            await emitVisibleSnapshot()
        } else {
            await observer(
                ActivityLogCoreState(
                    isVisible: false,
                    filter: filter,
                    entries: [],
                    totalEntryCount: totalEntryCount,
                    warningOrErrorCount: warningOrErrorCount,
                    maxEntries: maxEntries
                )
            )
        }
    }

    package func selectFilter(_ newFilter: ActivityFilter) async {
        assertNotMainThread()
        filter = newFilter
        if isVisible {
            await emitVisibleSnapshot()
        } else {
            await observer(
                ActivityLogCoreState(
                    isVisible: false,
                    filter: filter,
                    entries: [],
                    totalEntryCount: totalEntryCount,
                    warningOrErrorCount: warningOrErrorCount,
                    maxEntries: maxEntries
                )
            )
        }
    }

    package func copyRedactedLog() async {
        assertNotMainThread()
        let entries = (try? await activityLogStore.recentEntries(filter: filter, limit: maxEntries)) ?? []
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let lines = entries.map { entry -> String in
            let ts = formatter.string(from: entry.timestamp)
            let status = entry.httpStatus.map { " \($0)" } ?? ""
            let latency = entry.durationMilliseconds.map { " (\($0)ms)" } ?? ""
            let details = entry.redactedDetails.map { " — \($0)" } ?? ""
            let link = entry.webURL.map { " <\($0.absoluteString)>" } ?? ""
            return
                "[\(ts)] \(entry.outcome.rawValue.uppercased()) \(entry.category.rawValue.uppercased())\(status)\(latency) \(entry.summary)\(details)\(link)"
        }
        let redactedText = SecretRedactor.redact(lines.joined(separator: "\n"))
        await clipboardCopier.copyString(redactedText)
    }

    package func clearAll() async throws {
        assertNotMainThread()
        try await activityLogStore.clearAll()
        totalEntryCount = 0
        warningOrErrorCount = 0
        await observer(
            ActivityLogCoreState(
                isVisible: isVisible,
                filter: filter,
                entries: [],
                totalEntryCount: 0,
                warningOrErrorCount: 0,
                maxEntries: maxEntries
            )
        )
    }

    private func emitVisibleSnapshot() async {
        await observer(await loadState())
    }

    /// Counts always cover the whole log; entries are only loaded while the sidebar is visible.
    private func loadState() async -> ActivityLogCoreState {
        let allEntries = (try? await activityLogStore.recentEntries(filter: .all, limit: maxEntries)) ?? []
        totalEntryCount = allEntries.count
        warningOrErrorCount = allEntries.filter { $0.outcome == .warning || $0.outcome == .error }.count
        let visibleEntries =
            isVisible
            ? ((try? await activityLogStore.recentEntries(filter: filter, limit: maxEntries)) ?? [])
            : []
        return ActivityLogCoreState(
            isVisible: isVisible,
            filter: filter,
            entries: visibleEntries,
            totalEntryCount: totalEntryCount,
            warningOrErrorCount: warningOrErrorCount,
            maxEntries: maxEntries
        )
    }
}
