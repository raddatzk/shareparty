import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let server = ServerController()
    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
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
}
