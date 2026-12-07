import Domain
import Foundation
import Testing
import UI

@Suite("Settings, Keyboard Shortcuts & Snapshot Fixtures Tests")
struct SettingsAndShortcutsTests {
    @Test("KeyboardShortcutRouter maps all triage keys and suppresses them while editing text or inside overlays")
    func keyboardShortcutRoutingAndSuppression() {
        let prCard = SnapshotFixtures.samplePRBlockerCard
        let issueCard = SnapshotFixtures.sampleIssueCard

        let prContext = ShortcutRoutingContext(
            isEditingText: false,
            hasOpenOverlayOrComposer: false,
            focusedCard: prCard
        )
        #expect(
            KeyboardShortcutRouter.resolve(key: .character("o"), hasCommandOrControl: false, context: prContext)
                == .openOnGitHub(prCard.url))
        #expect(
            KeyboardShortcutRouter.resolve(key: .character("c"), hasCommandOrControl: false, context: prContext)
                == .openComposer(.commentOnly))
        #expect(
            KeyboardShortcutRouter.resolve(key: .character("a"), hasCommandOrControl: false, context: prContext)
                == .openComposer(.approve))
        #expect(
            KeyboardShortcutRouter.resolve(key: .character("r"), hasCommandOrControl: false, context: prContext)
                == .openComposer(.requestChanges))
        #expect(
            KeyboardShortcutRouter.resolve(key: .character("m"), hasCommandOrControl: false, context: prContext)
                == .markNotificationRead(prCard.id))
        #expect(
            KeyboardShortcutRouter.resolve(key: .character("d"), hasCommandOrControl: false, context: prContext)
                == .openCopilotDelegation)
        #expect(
            KeyboardShortcutRouter.resolve(key: .character("s"), hasCommandOrControl: false, context: prContext)
                == .toggleSnoozePopover)
        #expect(
            KeyboardShortcutRouter.resolve(key: .rightArrow, hasCommandOrControl: false, context: prContext)
                == .skipFocusedTask)

        // PR-only shortcuts (A, R) must be ignored on Issues!
        let issueContext = ShortcutRoutingContext(
            isEditingText: false, hasOpenOverlayOrComposer: false, focusedCard: issueCard)
        #expect(
            KeyboardShortcutRouter.resolve(key: .character("a"), hasCommandOrControl: false, context: issueContext)
                == nil)
        #expect(
            KeyboardShortcutRouter.resolve(key: .character("r"), hasCommandOrControl: false, context: issueContext)
                == nil)

        // Mark Read (M) ignored when card has no unread notification!
        let noNotifContext = ShortcutRoutingContext(
            isEditingText: false, hasOpenOverlayOrComposer: false,
            focusedCard: SnapshotFixtures.sampleCopilotSessionCard)
        #expect(
            KeyboardShortcutRouter.resolve(key: .character("m"), hasCommandOrControl: false, context: noNotifContext)
                == nil)

        // Text-editing suppression: single-letter shortcuts must return nil when editing text.
        let editingContext = ShortcutRoutingContext(
            isEditingText: true, hasOpenOverlayOrComposer: true, focusedCard: prCard)
        #expect(
            KeyboardShortcutRouter.resolve(key: .character("c"), hasCommandOrControl: false, context: editingContext)
                == nil)
        #expect(
            KeyboardShortcutRouter.resolve(key: .character("a"), hasCommandOrControl: false, context: editingContext)
                == nil)
        #expect(
            KeyboardShortcutRouter.resolve(key: .rightArrow, hasCommandOrControl: false, context: editingContext) == nil
        )
        // Esc dismisses open overlay/composer cleanly even while editing!
        #expect(
            KeyboardShortcutRouter.resolve(key: .escape, hasCommandOrControl: false, context: editingContext)
                == .dismissOverlay)

        // Command-modified keys are left to macOS CommandMenu (not intercepted as single-letter shortcuts).
        #expect(
            KeyboardShortcutRouter.resolve(key: .character("r"), hasCommandOrControl: true, context: prContext) == nil)
    }

    @Test("SettingsView and all deterministic SnapshotFixtures variants construct cleanly on @MainActor")
    @MainActor
    func settingsAndAllPreviewFixturesConstruct() {
        #expect(SnapshotFixtures.allAsyncStateSnapshots.count == 9)
        for (_, snapshot) in SnapshotFixtures.allAsyncStateSnapshots {
            let store = AppUIStore { _ in }
            store.commit(snapshot)
            _ = RootView(store: store)
            _ = SettingsView(store: store)
        }
    }
}
