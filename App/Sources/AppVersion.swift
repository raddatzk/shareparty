import Foundation

/// The running app's version and its GitHub release, shown in the popover footer. Release builds
/// get the tag's version stamped into Info.plist by scripts/build-app.sh; a dev build (`make build`)
/// keeps project.yml's placeholder and is shown as "dev", linking to the release list.
enum AppVersion {
    static let repository = URL(string: "https://github.com/raddatzk/shareparty")!

    /// project.yml's CFBundleShortVersionString, never stamped by a release.
    private static let placeholder = "0.0.1"

    static var version: String? {
        guard let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              !short.isEmpty, short != placeholder
        else { return nil }
        return short
    }

    static var label: String { version.map { "v\($0)" } ?? "dev" }

    static var releaseURL: URL {
        guard let version else { return repository.appending(path: "releases") }
        return repository.appending(path: "releases/tag/v\(version)")
    }
}
