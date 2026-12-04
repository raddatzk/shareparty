import AppKit
import SwiftUI

/// The menu bar presence: an AppKit `NSStatusItem` whose click opens an `NSPopover` with SwiftUI
/// content (CONCEPT.md "Menu bar icon" / "Popover"). AppKit is required here because dropping files
/// onto the icon needs the status button as an `NSView` — SwiftUI's `MenuBarExtra` gives no access to
/// it. A `DropView` laid over the button accepts files dropped on the icon and offers them by
/// reference (CONCEPT.md "Dropping onto the menu bar icon creates a file reference").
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

            let dropView = DropView { [weak server] urls in
                server?.shareFiles(urls)
            }
            dropView.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(dropView)
            NSLayoutConstraint.activate([
                dropView.topAnchor.constraint(equalTo: button.topAnchor),
                dropView.bottomAnchor.constraint(equalTo: button.bottomAnchor),
                dropView.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                dropView.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            ])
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
