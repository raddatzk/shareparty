import AppKit
import SwiftUI

/// The menu bar presence: an AppKit `NSStatusItem` whose click opens an `NSPopover` with SwiftUI
/// content (CONCEPT.md "Menu bar icon" / "Popover"). AppKit is required here because dropping files
/// onto the icon (v0.2) needs the status button as an `NSView` — SwiftUI's `MenuBarExtra` gives no
/// access to it. Drag-and-drop onto the icon is a v0.2 roadmap item and not wired up yet.
@MainActor
final class StatusItemController {
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let server: ServerController

    init(server: ServerController) {
        self.server = server
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "square.and.arrow.up",
                                   accessibilityDescription: "shareparty")
            button.image?.isTemplate = true
            button.action = #selector(togglePopover)
            button.target = self
        }

        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: PopoverView(server: server))
    }

    /// Opens the popover programmatically, e.g. on first launch so the setup card is visible.
    func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}
