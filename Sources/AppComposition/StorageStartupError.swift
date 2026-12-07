public import Foundation
public import UI

/// Local storage that couldn't be opened at launch. The app shows a recovery screen instead of starting.
public struct StorageStartupError: Error, Equatable, Sendable {
    public enum Component: String, Equatable, Sendable {
        case storageLocation
        case userState
        case githubCache
        case artifactBlobs
    }

    public let component: Component
    /// File or folder that failed to open, when known.
    public let location: URL?
    public let reason: String

    public init(component: Component, location: URL?, reason: String) {
        self.component = component
        self.location = location
        self.reason = reason
    }

    public init(component: Component, location: URL?, underlying: any Error) {
        self.init(
            component: component,
            location: location,
            reason: (underlying as? any LocalizedError)?.errorDescription ?? String(describing: underlying)
        )
    }
}

extension StartupFailureDisplay {
    /// Plain-language description of why startup failed. Any non-storage error is reported generically.
    public init(_ error: any Error) {
        guard let storageError = error as? StorageStartupError else {
            self.init(
                title: "Right Meow couldn't start",
                message: "Something went wrong while starting up. Try again, or quit and reopen Right Meow.",
                technicalDetail: String(describing: error),
                dataFolderURL: nil
            )
            return
        }

        let whatFailed = switch storageError.component {
        case .storageLocation:
            "Right Meow couldn't find or create its data folders in your Library."
        case .userState:
            "Right Meow couldn't open your saved snoozes and activity history."
        case .githubCache:
            "Right Meow couldn't open or rebuild its GitHub cache."
        case .artifactBlobs:
            "Right Meow couldn't open its cache of downloaded GitHub content."
        }
        let location = storageError.location.map { "\n\($0.path)" } ?? ""
        self.init(
            title: "Right Meow can't open its data",
            message: "\(whatFailed) Nothing has been deleted. Check that your disk has free space and that you have access to the folder, then try again.",
            technicalDetail: "\(storageError.reason)\(location)",
            dataFolderURL: storageError.location?.deletingLastPathComponent()
        )
    }
}
