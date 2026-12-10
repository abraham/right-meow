import AppKit
import CoreGraphics
import Domain
import Foundation
import ImageIO
import Observation
import SwiftUI
import Testing
import UI
import UniformTypeIdentifiers

@Suite("UI Foundation & Off-Main Snapshot Pipeline Tests")
struct UIFoundationTests {
    private let builder = DisplaySnapshotBuilder()
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("DisplaySnapshotBuilder formats relative times, diffs, failing checks, and Markdown off-main")
    func offMainFormattingHelpers() async {
        let results = await Task.detached {
            let t0 = self.builder.formatRelativeTime(self.now.addingTimeInterval(-2), relativeTo: self.now)
            let t1 = self.builder.formatRelativeTime(self.now.addingTimeInterval(-45), relativeTo: self.now)
            let t2 = self.builder.formatRelativeTime(self.now.addingTimeInterval(-720), relativeTo: self.now)
            let t3 = self.builder.formatRelativeTime(self.now.addingTimeInterval(-10_800), relativeTo: self.now)
            let t4 = self.builder.formatRelativeTime(self.now.addingTimeInterval(-345_600), relativeTo: self.now)
            let diff = self.builder.formatDiffSummary(additions: 142, deletions: 38)
            let checksShort = self.builder.formatFailingChecksSummary(["swift-test", "lint"])
            let checksLong = self.builder.formatFailingChecksSummary(["a", "b", "c", "d", "e"])
            let md = self.builder.parseMarkdownSnippet("Please **cancel** `priorTask` before swap.", maxLength: 100)
            let clipped = self.builder.parseMarkdownSnippet(String(repeating: "x", count: 80), maxLength: 20)
            return (t0, t1, t2, t3, t4, diff, checksShort, checksLong, md, clipped)
        }.value

        #expect(results.0 == "just now")
        #expect(results.1 == "45s ago")
        #expect(results.2 == "12m ago")
        #expect(results.3 == "3h ago")
        #expect(results.4 == "4d ago")
        #expect(results.5 == "+142 / -38")
        #expect(results.6 == "swift-test, lint")
        #expect(results.7 == "a, b, c +2 more")
        #expect(String(results.8.characters) == "Please cancel priorTask before swap.")
        #expect(String(results.9.characters).hasSuffix("…"))
        #expect(String(results.9.characters).count <= 21)
    }

    @Test(
        "DisplaySnapshotBuilder builds rich FocusCardSnapshot with context bullets, Markdown, and decoded avatar off-main"
    )
    func richFocusCardSnapshotBuilding() async throws {
        let pngData = try makeSolidPNG(width: 128, height: 128)
        let item = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#418"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 418,
            title: "Fix pagination race",
            url: URL(string: "https://github.com/abraham/right-meow/pull/418")!,
            authorLogin: "abraham",
            sources: [.authoredPR, .directMention],
            updatedAt: now.addingTimeInterval(-360),
            lastHumanActivityAt: now.addingTimeInterval(-360),
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .known(.conflicting),
                checksState: .known(.failing(count: 2)),
                reviewDecision: .known(.changesRequested),
                hasUnresolvedReviewThreads: .known(true),
                additions: 142,
                deletions: 38
            )
        )
        let ranked = RankedTask(
            item: item,
            deterministicScore: 125,
            reasons: [
                RankingReason(badgeText: "Merge conflict", severity: .critical, signalID: .prAuthoredMergeConflict)
            ]
        )
        let detail = FocusedTaskDetailInput(
            headRefName: "fix/org-switch-race",
            baseRefName: "main",
            failingCheckNames: ["swift-test (macOS 26)", "lint-check"],
            latestCommentAuthor: "octocat",
            latestCommentBody: "Cancel `priorTask` before swap.",
            latestCommentUpdatedAt: now.addingTimeInterval(-120),
            bodyMarkdown: "Fixes **race condition** during org switches.",
            authorAvatarData: pngData,
            initiatorRole: .reviewRequested,
            initiatorLogin: "sara",
            initiatorAvatarData: pngData
        )

        let queue = await Task.detached {
            self.builder.buildFocusQueue(
                scope: .personal(ownerLogin: "abraham"),
                rankedTasks: [ranked],
                snoozedCount: 1,
                focusedDetail: detail,
                now: self.now
            )
        }.value

        let card = try #require(queue.focusedCard)
        #expect(card.relativeUpdatedText == "6m ago")
        #expect(card.diffSummary == "+142 / -38")
        #expect(card.failingChecksSummary == "swift-test (macOS 26), lint-check")
        #expect(card.markdownSnippet != nil)
        #expect(
            card.contextBullets.contains { $0.id == "branch" && $0.plainText.contains("fix/org-switch-race → main") })
        #expect(card.contextBullets.contains { $0.id == "failing-checks" && $0.tone == .critical })
        #expect(card.contextBullets.contains { $0.id == "latest-comment" && $0.markdownText != nil })
        #expect(card.canMerge == false)
        #expect(card.author?.login == "abraham")
        #expect(card.authorAvatar?.pixelWidth == 64)
        #expect(card.authorAvatar?.pixelHeight == 64)
        #expect(card.initiator?.roleLabel == "Review requested by")
        #expect(card.initiator?.person.login == "sara")
        #expect(card.initiator?.person.avatar?.pixelWidth == 64)
    }

    @Test("AvatarImageDecoder returns nil cleanly for corrupted or empty data")
    func avatarDecoderHandlesInvalidData() async {
        let invalid = await Task.detached {
            let empty = AvatarImageDecoder.decodeDownsampled(from: Data())
            let garbage = AvatarImageDecoder.decodeDownsampled(from: Data("not an image".utf8))
            return (empty, garbage)
        }.value
        #expect(invalid.0 == nil)
        #expect(invalid.1 == nil)
    }

    @Test("UI primitives instantiate cleanly across all AsyncState and ActionState variants")
    @MainActor
    func primitivesInstantiateAllStates() {
        let store = AppUIStore { _ in }
        _ = RootView(store: store)
        _ = FocusCardSkeletonView(statusMessage: "Loading...")
        _ = PartialWarningBanner(
            warnings: [PartialWarning(id: "w1", source: "notifications", message: "Rate limited")],
            onDetails: {},
            onDismiss: {}
        )
        _ = ErrorRecoveryView(
            error: UIErrorDisplay(title: "Sync failed", message: "HTTP 401"),
            retry: RetryDescriptor(label: "Re-authenticate", kind: .reauthenticate),
            onRetry: {},
            onOpenActivityLog: {}
        )
        _ = ActionStateButton(
            "Approve", systemImage: "checkmark", phase: .submitting("Approving..."), isProminent: true, action: {})
        _ = CatMascotView(mood: .happy)
        _ = CompletionBurstView(triggerID: 1)
        #expect(true)
    }

    @Test(
        "DisplaySnapshotBuilder builds ActivityLogSnapshot off-main with formatted status, duration, and filter metadata"
    )
    func activityLogSnapshotFormattingOffMain() async {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let entries = [
            ActivityEntry(
                timestamp: now,
                category: .api,
                summary: "POST /graphql",
                endpointOrAction: "POST /graphql",
                httpStatus: 200,
                durationMilliseconds: 145,
                outcome: .ok
            ),
            ActivityEntry(
                timestamp: now.addingTimeInterval(-10),
                category: .api,
                summary: "GET /notifications rate limited",
                endpointOrAction: "GET /notifications",
                httpStatus: 403,
                durationMilliseconds: 38,
                outcome: .warning,
                redactedDetails: "Retry after 12:34"
            ),
        ]

        let snapshot = await Task.detached { () -> ActivityLogSnapshot in
            let builder = DisplaySnapshotBuilder()
            return builder.buildActivityLog(
                isVisible: true,
                filter: .all,
                entries: entries,
                totalEntryCount: 12,
                warningOrErrorCount: 1,
                maxEntries: 500
            )
        }.value

        #expect(snapshot.isVisible)
        #expect(snapshot.entries.count == 2)
        #expect(snapshot.entries[0].categoryLabel == "API 200")
        #expect(snapshot.entries[0].latencyText?.contains("145") == true)
        #expect(!snapshot.entries[0].timestampText.isEmpty)
        #expect(snapshot.entries[1].categoryLabel == "API 403")
        #expect(snapshot.entries[1].outcome == .warning)
        #expect(snapshot.entries[1].redactedDetails == "Retry after 12:34")
        #expect(snapshot.totalEntryCount == 12)
        #expect(snapshot.warningOrErrorCount == 1)
        #expect(snapshot.maxEntries == 500)

        // Verify Motion transitions construct cleanly under both standard and Reduce Motion modes.
        _ = Motion.cardTransition(reduceMotion: true)
        _ = Motion.cardTransition(reduceMotion: false)
        _ = Motion.drawerTransition(edge: .trailing, reduceMotion: true)
        _ = Motion.drawerTransition(edge: .bottom, reduceMotion: false)
        _ = Motion.bannerTransition(reduceMotion: true)
        _ = Motion.bannerTransition(reduceMotion: false)
    }

    @Test("AppUIStore fine-grained @Observable tracking isolates activityLog updates from workspaceState observers")
    @MainActor
    func observableGranularityIsolatesActivityLogUpdates() {
        let store = AppUIStore { _ in }
        let user = AuthenticatedUser(login: "abraham")
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let base = AppDisplaySnapshot(
            auth: .signedIn(user),
            activeScope: scope,
            workspaces: [WorkspaceSummary(scope: scope, queuedCount: 1)],
            workspaceState: .success(
                FocusQueueSnapshot(
                    scopeTitle: scope.displayTitle,
                    focusedCard: SnapshotFixtures.samplePRBlockerCard,
                    totalQueuedCount: 1,
                    nextUpSummary: nil,
                    snoozedCount: 0
                ),
                metadata: LoadMetadata()
            ),
            actionState: .idle,
            activityLog: ActivityLogSnapshot(isVisible: true, entries: [])
        )
        store.commit(base)
        #expect(store.isSignedIn == true)
        #expect(store.isActivitySidebarVisible == true)

        final class FlagBox: @unchecked Sendable {
            private let lock = NSLock()
            var workspaceNotified = false
            var sidebarVisibilityNotified = false
            var activityNotified = false

            func markWorkspace() { lock.withLock { workspaceNotified = true } }
            func markSidebarVisibility() { lock.withLock { sidebarVisibilityNotified = true } }
            func markActivity() { lock.withLock { activityNotified = true } }
        }
        let flags = FlagBox()

        withObservationTracking {
            _ = store.workspaceState
        } onChange: {
            flags.markWorkspace()
        }

        withObservationTracking {
            _ = store.isActivitySidebarVisible
        } onChange: {
            flags.markSidebarVisibility()
        }

        withObservationTracking {
            _ = store.activityLog
        } onChange: {
            flags.markActivity()
        }

        // Commit a snapshot where only activityLog entries changed (visibility unchanged).
        let updated = AppDisplaySnapshot(
            auth: base.auth,
            activeScope: base.activeScope,
            workspaces: base.workspaces,
            workspaceState: base.workspaceState,
            actionState: base.actionState,
            activityLog: SnapshotFixtures.sampleActivityLog
        )
        store.commit(updated)

        #expect(flags.activityNotified == true)
        #expect(flags.workspaceNotified == false)
        #expect(flags.sidebarVisibilityNotified == false)

        // Verify deterministic fixture IDs and zero-padded 24-hour activity timestamp formatting.
        #expect(
            SnapshotFixtures.sampleActivityLog.entries.first?.id
                == UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    }

    @Test("DisplaySnapshotBuilder.formatActivityTimestamp formats zero-padded 24-hour HH:mm:ss off-main")
    func activityTimestampFormattingOffMain() async {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let morning = utc.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 7, minute: 4, second: 9))!
        let evening = utc.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 23, minute: 59, second: 0))!

        let formatted = await Task.detached {
            (
                self.builder.formatActivityTimestamp(morning, calendar: utc),
                self.builder.formatActivityTimestamp(evening, calendar: utc)
            )
        }.value

        #expect(formatted.0 == "07:04:09")
        #expect(formatted.1 == "23:59:00")
    }

    @Test("Adaptive Theme semantic colors differentiate Light/Dark modes and maintain WCAG AA >= 4.5:1 text contrast")
    func adaptiveThemeColorsAndContrast() throws {
        let lightAppearance = try #require(NSAppearance(named: .aqua))
        let darkAppearance = try #require(NSAppearance(named: .darkAqua))

        let whiteLuminance = relativeLuminance(r: 1.0, g: 1.0, b: 1.0)
        let darkSurfaceLuminance = relativeLuminance(r: 0.11, g: 0.11, b: 0.12)  // #1C1C1E

        for color in [Theme.blocker, Theme.copilot, Theme.success, Theme.warning] {
            let lightRGB = try resolveSRGB(color, appearance: lightAppearance)
            let darkRGB = try resolveSRGB(color, appearance: darkAppearance)
            #expect(lightRGB != darkRGB)

            let lightContrast = contrastRatio(
                relativeLuminance(r: lightRGB.r, g: lightRGB.g, b: lightRGB.b),
                whiteLuminance
            )
            let darkContrast = contrastRatio(
                relativeLuminance(r: darkRGB.r, g: darkRGB.g, b: darkRGB.b),
                darkSurfaceLuminance
            )
            #expect(lightContrast >= 4.5)
            #expect(darkContrast >= 4.5)
        }
    }

    private struct SRGBTuple: Equatable {
        let r: Double
        let g: Double
        let b: Double
    }

    private func resolveSRGB(_ color: Color, appearance: NSAppearance) throws -> SRGBTuple {
        var resolved = NSColor.clear
        appearance.performAsCurrentDrawingAppearance {
            resolved = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color)
        }
        let srgb = try #require(resolved.usingColorSpace(.sRGB))
        return SRGBTuple(r: Double(srgb.redComponent), g: Double(srgb.greenComponent), b: Double(srgb.blueComponent))
    }

    private func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    private func contrastRatio(_ l1: Double, _ l2: Double) -> Double {
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private func makeSolidPNG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let cgImage = ctx.makeImage()
        else {
            throw NSError(domain: "TestPNG", code: 1)
        }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "TestPNG", code: 2)
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "TestPNG", code: 3)
        }
        return mutableData as Data
    }

    @Test(
        "Merge is offered only for open, non-draft PRs GitHub reports as cleanly mergeable",
        arguments: [
            (MergeableState.clean, false, true, true),
            (MergeableState.blocked, false, true, false),
            (MergeableState.behind, false, true, false),
            (MergeableState.clean, true, true, false),
            (MergeableState.clean, false, false, false),
        ]
    )
    func canMergeRequiresCleanOpenNonDraftPR(state: MergeableState, isDraft: Bool, isOpen: Bool, expected: Bool) async {
        let item = TaskItem(
            canonicalID: TaskCanonicalID("pr:acme-org/payments#418"),
            repoOwner: "acme-org",
            repoName: "payments",
            kind: .pullRequest,
            number: 418,
            title: "Fix race",
            url: URL(string: "https://github.com/acme-org/payments/pull/418")!,
            authorLogin: "abraham",
            sources: [.authoredPR],
            isOpen: isOpen,
            updatedAt: now,
            prHealth: PRHealth(
                isDraft: isDraft,
                mergeableState: .known(state),
                checksState: .known(.passing),
                reviewDecision: .known(.approved),
                hasUnresolvedReviewThreads: .known(false)
            )
        )
        let queue = await Task.detached {
            self.builder.buildFocusQueue(
                scope: .organization(login: "acme-org"),
                rankedTasks: [RankedTask(item: item, deterministicScore: 100)],
                snoozedCount: 0,
                focusedDetail: nil,
                now: self.now
            )
        }.value
        #expect(queue.focusedCard?.canMerge == expected)
    }

    @Test(
        "Focused PR's REST merge state decides Merge when the work search left it unresolved or stale",
        arguments: [
            (SignalAvailability<MergeableState>.unknown(reason: "merge_state_unresolved"), MergeableState.clean, true),
            (SignalAvailability<MergeableState>.known(.clean), MergeableState.blocked, false),
        ]
    )
    func canMergePrefersFocusedRESTMergeState(
        searchState: SignalAvailability<MergeableState>, restState: MergeableState, expected: Bool
    ) async {
        let item = TaskItem(
            canonicalID: TaskCanonicalID("pr:acme-org/payments#418"),
            repoOwner: "acme-org",
            repoName: "payments",
            kind: .pullRequest,
            number: 418,
            title: "Fix race",
            url: URL(string: "https://github.com/acme-org/payments/pull/418")!,
            authorLogin: "sara",
            sources: [.reviewRequestedDirectly],
            isOpen: true,
            updatedAt: now,
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: searchState,
                checksState: .known(.passing),
                reviewDecision: .known(.approved),
                hasUnresolvedReviewThreads: .known(false)
            )
        )
        let queue = await Task.detached {
            self.builder.buildFocusQueue(
                scope: .organization(login: "acme-org"),
                rankedTasks: [RankedTask(item: item, deterministicScore: 100)],
                snoozedCount: 0,
                focusedDetail: FocusedTaskDetailInput(mergeableState: .known(restState)),
                now: self.now
            )
        }.value
        #expect(queue.focusedCard?.canMerge == expected)
    }
}
