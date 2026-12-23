import Foundation
import ServiceManagement

/// Launch at login via the modern Service Management API (`SMAppService`, macOS 13+), as planned in
/// CONCEPT.md "Settings". Registers the main app as a per-user login item.
///
/// Registration is reliable only for a properly located and signed build — e.g. the app installed in
/// `/Applications` via the Homebrew cask. From a development build (run out of DerivedData, ad-hoc
/// signed) the system may refuse it; `setEnabled` then throws and the settings UI shows the reason.
@MainActor
enum LaunchAtLogin {
    /// Whether the app is currently registered to launch at login.
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// macOS waits for the user to allow it in System Settings.
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    /// Turns launch at login on or off. Throws if the system refuses the change.
    static func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        if enabled {
            if service.status != .enabled { try service.register() }
        } else {
            if service.status == .enabled { try service.unregister() }
        }
    }
}
