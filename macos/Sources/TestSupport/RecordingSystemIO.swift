package import Foundation
package import Storage

/// Records opened URLs and copied strings instead of touching `NSWorkspace` or the pasteboard.
package actor RecordingSystemIO: URLOpening, ClipboardCopying {
    package private(set) var openedURLs: [URL] = []
    package private(set) var copiedStrings: [String] = []

    package init() {}

    package func openExternalURL(_ url: URL) async throws {
        openedURLs.append(url)
    }

    package func copyString(_ value: String) async {
        copiedStrings.append(value)
    }
}
