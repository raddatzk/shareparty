import AppKit
import UniformTypeIdentifiers

/// The macOS Share Extension (CONCEPT.md "Share Extension: entry in the Share menu, hand-off to the
/// app via App Group"). It is sandboxed and gets only read access to the items being shared, so it
/// cannot talk to the server or the store directly. Instead it copies each shared file into the App
/// Group outbox, where the running app imports it.
///
/// Each item is written into a staging folder first and then moved into `outbox/<uuid>` with a single
/// atomic rename, so the app never sees a half-written item.
final class ShareViewController: NSViewController {
    private let label = NSTextField(labelWithString: String(localized: "Sending to shareparty…"))

    override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 96))
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 16),
        ])
        view = container
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        Task { await process() }
    }

    private func process() async {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }

        guard let outbox = AppGroup.outboxURL, let staging = AppGroup.stagingURL else {
            return finish(error: String(localized: "shareparty is not set up for sharing yet."))
        }
        do {
            try FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            return finish(error: String(localized: "Could not reach the shareparty folder."))
        }

        var handed = 0
        for provider in providers {
            guard let source = await loadFileURL(from: provider) else { continue }
            if (try? hand(off: source, outbox: outbox, staging: staging)) != nil { handed += 1 }
        }

        if handed == 0 {
            finish(error: String(localized: "Nothing could be shared. Try sharing a file."))
        } else {
            finish(error: nil)
        }
    }

    /// Resolves a file URL from an attachment, loading a local copy the sandbox can read.
    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        let fileType = UTType.fileURL.identifier
        if provider.hasItemConformingToTypeIdentifier(fileType) {
            let item = try? await provider.loadItem(forTypeIdentifier: fileType)
            if let url = item as? URL { return url }
            if let data = item as? Data,
               let url = URL(dataRepresentation: data, relativeTo: nil) { return url }
        }
        // Fall back to a file representation for providers that expose data, not a URL.
        if provider.hasItemConformingToTypeIdentifier(UTType.data.identifier) {
            return await withCheckedContinuation { continuation in
                // @Sendable: the handler runs on a background queue. Without it the closure would be
                // main-actor isolated (it is written in this main-actor controller), and Swift 6's
                // runtime check traps when it runs elsewhere.
                _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.data.identifier) { @Sendable url, _ in
                    // The URL is only valid inside this closure: copy it out synchronously.
                    guard let url else { return continuation.resume(returning: nil) }
                    let copy = FileManager.default.temporaryDirectory
                        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
                        .appending(path: url.lastPathComponent)
                    try? FileManager.default.createDirectory(
                        at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? FileManager.default.copyItem(at: url, to: copy)
                    continuation.resume(returning: FileManager.default.fileExists(atPath: copy.path) ? copy : nil)
                }
            }
        }
        return nil
    }

    /// Copies `source` into `staging/<uuid>/<name>`, then renames that folder into the outbox so it
    /// appears to the app atomically.
    private func hand(off source: URL, outbox: URL, staging: URL) throws {
        let id = UUID().uuidString
        let stageFolder = staging.appending(path: id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stageFolder, withIntermediateDirectories: true)
        let name = source.lastPathComponent.isEmpty ? "file" : source.lastPathComponent
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try FileManager.default.copyItem(at: source, to: stageFolder.appending(path: name))
        try FileManager.default.moveItem(at: stageFolder,
                                         to: outbox.appending(path: id, directoryHint: .isDirectory))
    }

    private func finish(error: String?) {
        if let error {
            label.stringValue = error
            NSLog("shareparty share extension: %@", error)
        }
        // A brief beat so the window is not a flash; then complete the request.
        DispatchQueue.main.asyncAfter(deadline: .now() + (error == nil ? 0.2 : 1.2)) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
        }
    }
}
