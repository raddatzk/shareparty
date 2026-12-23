import AppKit
import SwiftUI

/// The full activity list in its own window: every share, newest first, including withdrawn ones
/// (shown struck through). The popover only shows the latest few active shares; this is "Show all…".
/// Each row offers the same actions, including Delete (hard-delete). Updates live as shares change.
struct ActivityView: View {
    let server: ServerController

    var body: some View {
        ScrollView {
            if server.recentItems.isEmpty {
                Text("No shares yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 40)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(server.recentItems) { item in
                        InboxRow(item: item, server: server)
                            .padding(.vertical, 4)
                        Divider()
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 440, height: 500)
    }
}

/// Owns the single activity window and brings it to the front. Like `SettingsWindowController`, the app
/// is an accessory, so it activates itself before showing the window; the window is kept (not released)
/// so reopening it is cheap and keeps scroll state.
@MainActor
final class ActivityWindowController {
    private let server: ServerController
    private var window: NSWindow?

    init(server: ServerController) { self.server = server }

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: ActivityView(server: server))
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "shareparty Activity")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
