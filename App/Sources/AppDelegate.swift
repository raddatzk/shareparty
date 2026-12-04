import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let server = ServerController()
    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = StatusItemController(server: server)
        server.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        server.stop()
    }
}
