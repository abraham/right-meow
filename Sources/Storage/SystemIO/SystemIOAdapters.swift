public import Foundation
import AppKit

/// Validates that external URLs strictly use `https://` before opening via NSWorkspace.
public struct SystemURLOpener: URLOpening {
    public init() {}

    public func openExternalURL(_ url: URL) async throws {
        guard url.scheme?.lowercased() == "https" else {
            throw SystemIOError.disallowedURLScheme(url.scheme)
        }
        let opened = await MainActor.run {
            NSWorkspace.shared.open(url)
        }
        if !opened {
            throw SystemIOError.openFailed(url)
        }
    }
}

public struct SystemClipboardCopier: ClipboardCopying {
    public init() {}

    public func copyString(_ value: String) async {
        await MainActor.run {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(value, forType: .string)
        }
    }
}
