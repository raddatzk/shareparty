#if DEBUG
import AppKit
import SwiftUI

/// Draws the popover and the Settings tabs with made-up data into PNG files, to look at them without
/// the running app: `shareparty --selftest-render DIR [-AppleLanguages "(de)"]` (debug builds only).
/// Touches neither the Keychain nor the store, and starts no server.
@MainActor
enum RenderSelfTest {
    static func runIfAsked() -> Bool {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--selftest-render"), args.count > index + 1 else { return false }
        let folder = URL(filePath: args[index + 1])
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let items: [ServerController.RecentItem] = [
            .init(id: UUID(), content: .file(name: "Invoice 2026-12.pdf", size: 482_113, path: "/etc/hosts"), revoked: false),
            .init(id: UUID(), content: .text("See https://example.com for the details of the trip next week"), revoked: false),
            .init(id: UUID(), content: .text("old"), revoked: true),
        ]
        let soon = Date.now.addingTimeInterval(2400)
        let states: [(String, ServerController)] = [
            ("on", .init(sample: .running, items: items, offAt: soon)),
            ("public", .init(sample: .running, items: items, offAt: soon, funnel: .on(url: "https://mac.example.ts.net/"))),
            ("no-internet", .init(sample: .running, offAt: soon, funnel: .unavailable("Tailscale is not connected."))),
            ("off", .init(sample: .stopped, items: items)),
            ("failed", .init(sample: .failed("bind: address already in use"))),
            ("setup", .init(sample: .stopped, needsSetup: true)),
        ]
        for (name, server) in states {
            save(PopoverView(server: server), size: nil, to: folder.appending(path: "popover-\(name).png"))
        }
        save(PopoverView(server: states[1].1), size: nil, dark: true, to: folder.appending(path: "popover-public-dark.png"))
        let size = NSSize(width: 560, height: 760)
        let server = states[1].1
        save(GeneralTab(server: server), size: size, to: folder.appending(path: "settings-general.png"))
        save(ConnectionTab(server: server), size: size, to: folder.appending(path: "settings-connection.png"))
        save(SecurityTab(server: server), size: size, to: folder.appending(path: "settings-security.png"))
        return true
    }

    private static func save(_ view: some View, size: NSSize?, dark: Bool = false, to url: URL) {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size ?? host.fittingSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        // On a screen (outside its visible area): some controls only lay out there.
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        defer { window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor.windowBackgroundColor.setFill()
            host.bounds.fill()
            NSGraphicsContext.restoreGraphicsState()
            host.cacheDisplay(in: host.bounds, to: rep)
        }
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
