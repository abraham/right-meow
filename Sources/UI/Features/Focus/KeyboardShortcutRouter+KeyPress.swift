import AppKit
import Domain
import SwiftUI

extension KeyboardShortcutRouter {
    /// Resolves a SwiftUI key press against the store's current state and performs the resulting triage command.
    @MainActor
    static func handle(_ press: KeyPress, store: AppUIStore) -> KeyPress.Result {
        let mappedKey: TriageShortcutKey
        if press.key == .rightArrow {
            mappedKey = .rightArrow
        } else if press.key == .escape {
            mappedKey = .escape
        } else if !press.characters.isEmpty {
            mappedKey = .character(press.characters)
        } else {
            return .ignored
        }

        let isEditingText = (NSApp?.keyWindow?.firstResponder is NSTextView)
        let hasOverlay =
            store.inlineComposer != nil
            || store.closeReopenConfirmation != nil
            || store.copilotDelegation != nil
            || store.isWorkspaceSwitcherPresented
            || store.isSnoozePopoverPresented
            || store.isManageSnoozedPresented

        let focusedCard: FocusCardSnapshot?
        if case .success(let queue, _) = store.workspaceState {
            focusedCard = queue.focusedCard
        } else {
            focusedCard = nil
        }

        let context = ShortcutRoutingContext(
            isEditingText: isEditingText,
            hasOpenOverlayOrComposer: hasOverlay,
            focusedCard: focusedCard
        )
        let hasModifier = press.modifiers.contains(.command) || press.modifiers.contains(.control)
        guard
            let command = resolve(
                key: mappedKey,
                hasCommandOrControl: hasModifier,
                context: context
            )
        else {
            return .ignored
        }

        switch command {
        case .openOnGitHub(let url):
            store.send(.openExternalURL(url))
        case .openComposer(let mode):
            if let card = focusedCard {
                store.openInlineComposer(for: card, mode: mode)
            }
        case .markNotificationRead(let taskID):
            store.send(.markNotificationRead(taskID: taskID))
        case .openCopilotDelegation:
            store.openCopilotDelegation(for: focusedCard)
        case .toggleSnoozePopover:
            store.isSnoozePopoverPresented.toggle()
        case .skipFocusedTask:
            store.send(.skipFocusedTask)
        case .dismissOverlay:
            store.closeInlineComposer()
            store.closeCloseReopenConfirmation()
            store.closeCopilotDelegation()
            store.isWorkspaceSwitcherPresented = false
            store.isSnoozePopoverPresented = false
            store.isManageSnoozedPresented = false
        }
        return .handled
    }
}
