import AppKit
import UniformTypeIdentifiers

/// A transparent view laid over the status-bar button that accepts files dropped onto the menu bar
/// icon (CONCEPT.md "Dropping onto the menu bar icon creates a file reference"). The status button is
/// created by `NSStatusItem` and cannot be subclassed, so a subview registered for `.fileURL` receives
/// the drag instead and forwards the dropped URLs. While a valid drag hovers, the button is highlighted.
@MainActor
final class DropView: NSView {
    private let onDrop: ([URL]) -> Void

    init(onDrop: @escaping ([URL]) -> Void) {
        self.onDrop = onDrop
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // Let clicks fall through to the status button underneath; only drags are handled here.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard fileURLs(from: sender).isEmpty == false else { return [] }
        (superview as? NSButton)?.highlight(true)
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        (superview as? NSButton)?.highlight(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        (superview as? NSButton)?.highlight(false)
        let urls = fileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onDrop(urls)
        return true
    }

    /// Only plain files (no directories): a directory has no single stream to hand to a browser.
    private func fileURLs(from sender: any NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.item.identifier],
        ]
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: options) as? [URL] ?? []
        return urls.filter { url in
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            return exists && !isDir.boolValue
        }
    }
}
