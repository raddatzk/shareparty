import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var server = ServerController()
    private var statusItem: StatusItemController?
    private var isStarted = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if RenderSelfTest.runIfAsked() { return NSApp.terminate(nil) }
        #endif
        isStarted = true
        _ = Updater.shared // starts Sparkle's daily check (off in debug builds and without a signing key)
        let statusItem = StatusItemController(server: server)
        self.statusItem = statusItem
        NSApp.mainMenu = Self.editingMenu(settings: statusItem)
        if server.needsSetup {
            statusItem.showPopover()
        } else {
            server.start()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if isStarted { server.shutdown() }
    }

    /// Opening shareparty again (Finder, Spotlight) shows its settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusItem?.openSettings()
        return false
    }

    /// An accessory app shows no menu bar, but AppKit still routes ⌘V, ⌘C, ⌘X, ⌘A and ⌘Z through
    /// the main menu's key equivalents. Without these items the text fields in the popover and the
    /// Settings window can't paste, copy or undo from the keyboard; it also carries ⌘, ⌘W and ⌘Q. The
    /// menu is never visible, so its titles are not translated.
    private static func editingMenu(settings: StatusItemController) -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let main = NSMenu()
        let app = NSMenu(title: "shareparty")
        app.addItem(withTitle: "Settings…", action: #selector(StatusItemController.openSettings), keyEquivalent: ",").target = settings
        app.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        appItem.submenu = app
        main.addItem(appItem)
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }
}
