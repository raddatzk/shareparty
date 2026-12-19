import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let server = ServerController()
    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.editingMenu()
        _ = Updater.shared // starts Sparkle's daily check (off in debug builds and without a signing key)
        statusItem = StatusItemController(server: server)
        if server.needsSetup {
            statusItem?.showPopover()
        } else {
            server.start()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        server.shutdown()
    }

    /// An accessory app shows no menu bar, but AppKit still routes ⌘V, ⌘C, ⌘X, ⌘A and ⌘Z through
    /// the main menu's key equivalents. Without these items the text fields in the popover and the
    /// Settings window can't paste, copy or undo from the keyboard. The menu is never visible.
    private static func editingMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let main = NSMenu()
        main.addItem(NSMenuItem(title: "", action: nil, keyEquivalent: "")) // the app menu slot
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }
}
