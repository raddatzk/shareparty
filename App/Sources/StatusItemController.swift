import AppKit
import Observation
import SwiftUI

/// The menu bar presence: an AppKit `NSStatusItem` whose click opens an `NSPopover` with SwiftUI
/// content (CONCEPT.md "Menu bar icon" / "Popover"). AppKit is required here because dropping files
/// onto the icon needs the status button as an `NSView` — SwiftUI's `MenuBarExtra` gives no access to
/// it. A `DropView` laid over the button accepts files dropped on the icon and offers them by
/// reference (CONCEPT.md "Dropping onto the menu bar icon creates a file reference").
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let server: ServerController
    private let menu = NSMenu()
    private lazy var settingsWindow = SettingsWindowController(server: server)
    private lazy var activityWindow = ActivityWindowController(server: server)

    init(server: ServerController) {
        self.server = server
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        menu.delegate = self

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "square.and.arrow.up",
                                   accessibilityDescription: "shareparty")
            button.image?.isTemplate = true
            // A left click opens the popover, a right click (or ⌃-click) a plain menu.
            button.action = #selector(clicked)
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])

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
                                  openActivity: { [weak self] in self?.openActivity() }))
        // Report the SwiftUI content's size to the popover, so it sizes (and positions) itself to the
        // actual content. Without this the popover works from a stale size: a long inbox clipped its
        // top, a short one left it hanging well below the menu bar icon.
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting

        observeStatus()
    }

    /// Closes the transient popover and brings the Settings window to the front.
    @objc func openSettings() {
        popover.performClose(nil)
        settingsWindow.show()
    }

    /// Closes the transient popover and brings the full activity window to the front.
    @objc private func openActivity() {
        popover.performClose(nil)
        activityWindow.show()
    }

    // MARK: Right-click menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(info(server.statusText))
        menu.addItem(.separator())
        if server.needsSetup {
            menu.addItem(action(String(localized: "Set a Password…"), #selector(openPopover)))
        } else {
            let on = action(String(localized: "On"), #selector(toggleServer))
            on.state = server.isRunning || server.state == .starting ? .on : .off
            menu.addItem(on)
            if server.funnelConfirmed, server.isRunning {
                let internet = action(String(localized: "Internet access"), #selector(toggleInternet))
                internet.state = server.funnelEnabled ? .on : .off
                menu.addItem(internet)
            }
            if server.offAt != nil { menu.addItem(action(String(localized: "Restart Timer"), #selector(restartTimer))) }
        }
        menu.addItem(.separator())
        menu.addItem(action(String(localized: "Show All Shares…"), #selector(openActivity)))
        menu.addItem(action(String(localized: "Settings…"), #selector(openSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(info(String(localized: "Version \(AppVersion.label)")))
        let update = action(String(localized: "Check for Updates…"), #selector(checkForUpdates))
        // The menu enables items by their action: no action while Sparkle can't check.
        if !(Updater.shared.isAvailable && Updater.shared.canCheck) { update.action = nil }
        menu.addItem(update)
        menu.addItem(action(String(localized: "Quit shareparty"), #selector(quit), key: "q"))
    }

    private func info(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func action(_ title: String, _ selector: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func openPopover() { showPopover() }
    @objc private func toggleServer() { server.toggle() }
    @objc private func toggleInternet() { server.setFunnelEnabled(!server.funnelEnabled) }
    @objc private func restartTimer() { server.resetAutoOff() }
    @objc private func checkForUpdates() { Updater.shared.checkForUpdates() }
    @objc private func quit() { NSApp.terminate(nil) }

    /// Opens the popover programmatically, e.g. on first launch so the setup card is visible.
    func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        open(from: button)
    }

    @objc private func clicked() {
        guard let button = statusItem.button else { return }
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            popover.performClose(nil)
            statusItem.menu = menu
            button.performClick(nil)
            statusItem.menu = nil
        } else if popover.isShown {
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
                                   accessibilityDescription: String(localized: "shareparty: server error"))?
                .withSymbolConfiguration(config)
            button.image?.isTemplate = false
            button.toolTip = String(localized: "shareparty couldn’t start the server — open to fix the port in Settings")
        } else {
            button.image = NSImage(systemSymbolName: "square.and.arrow.up",
                                   accessibilityDescription: "shareparty")
            button.image?.isTemplate = true
            button.toolTip = nil
        }

        // Greyed out while the server is off (CONCEPT.md "Menu bar icon").
        button.appearsDisabled = !failed && state != .running
        button.title = unseen > 0 ? " \(unseen)" : ""
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
    }
}
