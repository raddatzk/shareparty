import Foundation

/// The App Group shared between the app and the sandboxed Share Extension (CONCEPT.md "Share
/// Extension … hand-off to the app via App Group"). Compiled into both targets so they agree on the
/// identifier and the on-disk layout.
///
/// The extension (sandboxed, with only read access to the user-selected files) copies each shared
/// file into its own folder under `outbox/` and makes it appear atomically with a final rename, so
/// the app only ever sees a fully written folder. The app then imports and removes it. The group
/// container is `nil` until the `com.apple.security.application-groups` entitlement is provisioned for
/// this App Group — the code degrades to a no-op rather than crashing until then.
enum AppGroup {
    static let identifier = "group.me.raddatz.shareparty"

    /// The App Group container root, or `nil` when the entitlement is not provisioned.
    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    /// Where the extension drops finished items and the app picks them up.
    static var outboxURL: URL? {
        containerURL?.appending(path: "outbox", directoryHint: .isDirectory)
    }

    /// A scratch area on the same volume as the outbox, so a finished item can be moved into the
    /// outbox with a single atomic rename.
    static var stagingURL: URL? {
        containerURL?.appending(path: "staging", directoryHint: .isDirectory)
    }
}
