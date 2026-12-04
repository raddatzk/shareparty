import AppKit

// shareparty lives only in the menu bar (CONCEPT.md "UX"): no Dock icon, no main window.
// LSUIElement in Info.plist plus the accessory activation policy keep it out of the Dock.
let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
