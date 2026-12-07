import Foundation
import SharepartyCore
import SharepartyServer
import UniformTypeIdentifiers

/// Watches the App Group outbox where the sandboxed Share Extension drops shared files and imports
/// each into the inbox as an `.upload` share, so it downloads and deletes exactly like a file
/// uploaded from a browser (CONCEPT.md "Share Extension … hand-off to the app via App Group").
///
/// The extension writes each item into its own folder with a final atomic rename, so a folder in the
/// outbox is always complete. The watcher scans once at start and then on every change the kernel
/// reports on the outbox directory. The import work runs off the main actor; `onImported` is called
/// afterwards so the UI can refresh.
@MainActor
final class OutboxWatcher {
    private let store: Store
    private let uploads: Uploads
    private let onImported: @Sendable () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var fileDescriptor: Int32 = -1

    init(store: Store, uploads: Uploads, onImported: @escaping @Sendable () -> Void) {
        self.store = store
        self.uploads = uploads
        self.onImported = onImported
    }

    func start() {
        guard source == nil, let outbox = AppGroup.outboxURL else { return }
        try? FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
        scan()

        fileDescriptor = open(outbox.path, O_EVTONLY)
        guard fileDescriptor >= 0 else { return }
        let source = Self.makeSource(fileDescriptor: fileDescriptor) { [weak self] in
            Task { @MainActor in self?.scan() }
        }
        source.resume()
        self.source = source
    }

    /// Builds the dispatch source outside the main actor. Its handlers run on a global queue; closures
    /// written inside this @MainActor class would be main-actor isolated, and Swift 6's runtime check
    /// then traps when dispatch calls them there — which quit the app on every server stop (the cancel
    /// handler) and would on every outbox change (the event handler).
    private nonisolated static func makeSource(fileDescriptor fd: Int32,
                                               onChange: @escaping @Sendable () -> Void)
        -> DispatchSourceFileSystemObject {
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename], queue: .global())
        source.setEventHandler(handler: onChange)
        source.setCancelHandler { close(fd) }
        return source
    }

    func stop() {
        source?.cancel()
        source = nil
        fileDescriptor = -1
    }

    /// Imports every complete item currently in the outbox. Dot-prefixed entries are ignored (none
    /// are written today, but it keeps any future in-progress marker from being picked up early).
    private func scan() {
        guard let outbox = AppGroup.outboxURL else { return }
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: outbox, includingPropertiesForKeys: nil)) ?? []
        let folders = entries.filter { !$0.lastPathComponent.hasPrefix(".") }
        guard !folders.isEmpty else { return }

        let store = self.store
        let uploads = self.uploads
        let onImported = self.onImported
        Task.detached {
            var imported = false
            for folder in folders {
                if await Self.importItem(at: folder, store: store, uploads: uploads) { imported = true }
            }
            if imported { onImported() }
        }
    }

    /// Moves the single file in an outbox item folder into the inbox and records it as an upload from
    /// the Mac, then deletes the outbox folder. Returns whether a share was recorded.
    private static func importItem(at folder: URL, store: Store, uploads: Uploads) async -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { return false }
        defer { try? fm.removeItem(at: folder) }

        let files = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
        guard let source = files.first else { return false }
        let name = source.lastPathComponent

        let shareID = UUID()
        do {
            let dest = try uploads.makeFile(shareID: shareID, name: name)
            try? fm.removeItem(at: dest) // makeFile leaves an empty placeholder; replace it with the real file
            try fm.moveItem(at: source, to: dest)
            let values = try? dest.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
            let size = Int64(values?.fileSize ?? 0)
            let contentType = values?.contentType?.preferredMIMEType
            _ = try await store.recordUpload(id: shareID, filename: name, size: size,
                                             contentType: contentType, storedPath: dest.path)
            return true
        } catch {
            uploads.removeFile(shareID: shareID)
            return false
        }
    }
}
