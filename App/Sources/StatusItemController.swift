import AppKit
import Observation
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
    private lazy var settingsWindow = SettingsWindowController(server: server)
    private lazy var activityWindow = ActivityWindowController(server: server)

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
        let hosting = NSHostingController(
            rootView: PopoverView(server: server,
                                  openSettings: { [weak self] in self?.openSettings() },
                                  openActivity: { [weak self] in self?.openActivity() },
                                  checkForUpdates: { [weak self] in self?.checkForUpdates() }))
        // Report the SwiftUI content's size to the popover, so it sizes (and positions) itself to the
        // actual content. Without this the popover works from a stale size: a long inbox clipped its
        // top, a short one left it hanging well below the menu bar icon.
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting

        observeStatus()
    }

    /// Closes the transient popover and brings the Settings window to the front.
    private func openSettings() {
        popover.performClose(nil)
        settingsWindow.show()
    }

    /// Closes the transient popover and brings the full activity window to the front.
    private func openActivity() {
        popover.performClose(nil)
        activityWindow.show()
    }

    /// Closes the transient popover and lets Sparkle check; it shows the result in its own window.
    private func checkForUpdates() {
        popover.performClose(nil)
        Updater.shared.checkForUpdates()
    }

    /// Opens the popover programmatically, e.g. on first launch so the setup card is visible.
    func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        open(from: button)
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            open(from: button)
        }
    }

    private func open(from button: NSStatusBarButton) {
        server.markSeen()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    /// Redraws the status item whenever the unseen-items count or the server state changes: the badge
    /// for new items, and an error glyph when the server could not start (e.g. the port is in use), so
    /// the problem is visible from the menu bar and the popover points to Settings.
    /// `withObservationTracking` fires once, so it re-arms itself after each change.
    private func observeStatus() {
        withObservationTracking {
            applyStatus(unseen: server.unseenCount, state: server.state)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeStatus() }
        }
    }

    private func applyStatus(unseen: Int, state: ServerController.State) {
        guard let button = statusItem.button else { return }
        let failed: Bool = if case .failed = state { true } else { false }

        if failed {
            let config = NSImage.SymbolConfiguration(paletteColors: [.systemOrange])
            button.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill",
                                   accessibilityDescription: "shareparty: server error")?
                .withSymbolConfiguration(config)
            button.image?.isTemplate = false
            button.toolTip = "shareparty couldn’t start the server — open to fix the port in Settings"
        } else {
            button.image = NSImage(systemSymbolName: "square.and.arrow.up",
                                   accessibilityDescription: "shareparty")
            button.image?.isTemplate = true
            button.toolTip = nil
        }

        button.title = unseen > 0 ? " \(unseen)" : ""
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
    }
}
