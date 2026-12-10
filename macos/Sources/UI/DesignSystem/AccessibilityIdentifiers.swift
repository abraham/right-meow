package import Domain

/// Stable macOS Accessibility / XCUITest identifiers for core Right Meow surfaces.
package enum UIAccessibilityID {
    package static let focusCardMergeButton = "focusCard.mergeButton"
    package static let focusCardApproveWorkflowsButton = "focusCard.approveWorkflowsButton"
    package static let mergeConfirmationRoot = "mergeConfirmation.root"
    package static let startupFailureRoot = "startupFailure.root"
    package static let startupFailureRetryButton = "startupFailure.retryButton"
    package static let actionFailureBanner = "actionFailure.banner"

    package static let onboardingRoot = "onboarding.root"
    package static let onboardingSignInButton = "onboarding.signInButton"
    package static let onboardingAdvancedToggle = "onboarding.advancedToggle"
    package static let onboardingTokenPanel = "onboarding.tokenPanel"
    package static let onboardingTokenCommand = "onboarding.tokenCommand"
    package static let onboardingTokenCommandCopyButton = "onboarding.tokenCommandCopyButton"
    package static let onboardingTokenField = "onboarding.tokenField"
    package static let onboardingTokenSignInButton = "onboarding.tokenSignInButton"

    package static let deviceVerificationRoot = "deviceVerification.root"
    package static let deviceVerificationUserCode = "deviceVerification.userCode"
    package static let deviceVerificationCopyButton = "deviceVerification.copyButton"

    package static let toolbarWorkspaceSwitcher = "toolbar.workspaceSwitcher"
    package static let toolbarEventStreams = "toolbar.eventStreams"
    package static let toolbarRefresh = "toolbar.refresh"
    package static let toolbarActivityLog = "toolbar.activityLog"

    package static let eventStreamsPopover = "eventStreams.popover"
    package static func eventStreamRow(_ referenceLabel: String) -> String {
        "eventStreams.row.\(referenceLabel)"
    }

    package static let workspaceSwitcherPopover = "workspaceSwitcher.popover"
    package static func workspaceRow(_ scopeTitle: String) -> String {
        "workspaceSwitcher.row.\(scopeTitle)"
    }

    package static let focusCardRoot = "focusCard.root"
    package static let focusCardTitle = "focusCard.title"
    package static let focusCardAuthor = "focusCard.author"
    package static let focusCardInitiator = "focusCard.initiator"
    package static let focusCardReasons = "focusCard.reasons"
    package static let focusCardCommentButton = "focusCard.commentButton"
    package static let focusCardApproveButton = "focusCard.approveButton"
    package static let focusCardRequestChangesButton = "focusCard.requestChangesButton"
    package static let focusCardDelegateCopilotButton = "focusCard.delegateCopilotButton"
    package static let focusCardSnoozeButton = "focusCard.snoozeButton"
    package static let focusCardSkipButton = "focusCard.skipButton"

    package static let inboxZeroRoot = "inboxZero.root"
    package static let inboxZeroTitle = "inboxZero.title"

    package static let activitySidebarRoot = "activitySidebar.root"
    package static let activitySidebarCloseButton = "activitySidebar.closeButton"

    package static let inlineComposerRoot = "inlineComposer.root"
    package static let inlineComposerEditor = "inlineComposer.editor"
    package static let inlineComposerErrorBanner = "inlineComposer.errorBanner"
    package static let inlineComposerSubmitButton = "inlineComposer.submitButton"

    package static let copilotSheetRoot = "copilotSheet.root"
    package static let copilotSheetAvailableForm = "copilotSheet.availableForm"
    package static let copilotSheetUnavailableFallback = "copilotSheet.unavailableFallback"
    package static let copilotSheetOpenSettingsButton = "copilotSheet.openSettingsButton"

    package static let snoozePopoverRoot = "snoozePopover.root"
    package static func snoozePreset(_ presetRawValue: String) -> String {
        "snoozePopover.preset.\(presetRawValue)"
    }

    package static let settingsSignalsResetButton = "settings.signals.resetAll"
    package static func settingsSignalStepper(_ signalID: RankingSignalID) -> String {
        "settings.signals.stepper.\(signalID.rawValue)"
    }
}
