import AppKit
import Foundation
import Observation
import SharepartyCore
import SharepartyServer
import UniformTypeIdentifiers

/// Owns the embedded HTTP server, the store and the login credentials, and exposes their state to the
/// SwiftUI popover. The server runs in-process and shares the service layer with the UI
/// (CONCEPT.md "Architecture").
///
/// The CA and server certificate are persisted in the Keychain (`CertificateStore`): the CA stays the
/// same across launches (stable fingerprint), and the server certificate is reissued only when the
/// LAN IPs change — checked at start, not live while the server is already running.
@MainActor
@Observable
final class ServerController {
    enum State: Equatable {
        case stopped
        case starting
        case running
        case failed(String)
    }

    /// A recent share for the popover inbox: text to copy, or a file to reveal, drag out and withdraw.
    struct RecentItem: Identifiable, Equatable {
        enum Content: Equatable {
            case text(String)
            case file(name: String, size: Int64?, path: String?)
        }
        let id: UUID
        let content: Content
        let revoked: Bool

        var isFile: Bool { if case .file = content { return true } else { return false } }
        /// The on-disk file for a file share, when it still exists (for Reveal in Finder / drag-out).
        var fileURL: URL? {
            guard case let .file(_, _, path) = content, let path,
                  FileManager.default.fileExists(atPath: path) else { return nil }
            return URL(fileURLWithPath: path)
        }
    }

    private(set) var state: State = .stopped
    private(set) var addresses: [String] = []
    private(set) var fingerprint: String = ""
    private(set) var recentItems: [RecentItem] = []
    /// Number of shares that have appeared since the popover was last opened — drawn as a badge on the
    /// status item so received files are noticed without opening it.
    private(set) var unseenCount: Int = 0
    /// True until the Mac owner has set the password that remote browsers log in with.
    private(set) var needsSetup: Bool

    /// Share ids already shown to the user; anything outside this set counts towards `unseenCount`.
    /// `nil` until the first refresh, so the items already present at launch are treated as seen.
    @ObservationIgnored private var seenIDs: Set<UUID>?

    /// The HTTPS port. Chosen once at first launch and kept (CONCEPT.md "Setup and reachability"): a
    /// fixed well-known port would clash with the spike and other services, but the URL still has to
    /// stay stable so it can be typed or bookmarked on the other device — so it is random, then saved.
    let port: Int

    /// Upload size cap (CONCEPT.md "Still to decide" leaves the exact value open; 2 GiB for now).
    static let maxUploadBytes = 2 << 30

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var changesTask: Task<Void, Never>?
    @ObservationIgnored private var store: Store?
    @ObservationIgnored private var outboxWatcher: OutboxWatcher?
    @ObservationIgnored private let credentials: Credentials

    init() {
        self.credentials = Credentials(store: KeychainSecretStore())
        self.needsSetup = ((try? credentials.hasPassword()) ?? false) == false
        self.port = Self.persistentPort()
    }

    var isRunning: Bool { state == .running }

    func toggle() {
        switch state {
        case .running, .starting: stop()
        case .stopped, .failed: start()
        }
    }

    /// Sets the password remote browsers use, then starts the server. Called from the first-run card.
    func completeSetup(password: String) throws {
        try credentials.setPassword(password)
        needsSetup = false
        start()
    }

    func start() {
        guard task == nil, !needsSetup else { return }
        state = .starting
        do {
            let support = try Self.applicationSupportDirectory()
            let store = try Store(url: support.appending(path: "shareparty.sqlite"),
                                  macDeviceName: Host.localName)
            let interfaces = Host.ipv4Interfaces().filter { !$0.isTunnel }
            let certStore = CertificateStore(store: KeychainSecretStore())
            let ca = try certStore.loadOrCreateCA(commonName: "shareparty CA (\(Host.localName))")
            let dnsNames = ["\(Host.localName).local", "localhost"]
            let identity = try certStore.serverIdentity(
                from: ca,
                dnsNames: dnsNames,
                ipv4: interfaces.map(\.bytes) + [[127, 0, 0, 1]]
            )
            let uploads = Uploads(directory: support.appending(path: "inbox"),
                                  maxBytes: Self.maxUploadBytes)
            let server = SharepartyServer(
                store: store,
                web: try Self.bundleWeb(),
                credentials: credentials,
                configuration: .init(port: port, tls: identity, uploads: uploads)
            )

            self.store = store
            self.addresses = (["\(Host.localName).local"] + interfaces.map(\.address))
                .map { "https://\($0):\(port)/" }
            self.fingerprint = try ca.fingerprint
            self.state = .running

            // Import files handed over by the sandboxed Share Extension through the App Group outbox.
            let watcher = OutboxWatcher(store: store, uploads: uploads) { [weak self] in
                Task { @MainActor in await self?.refresh() }
            }
            watcher.start()
            self.outboxWatcher = watcher

            task = Task { [weak self] in
                do {
                    try await server.run()
                } catch is CancellationError {
                    // expected on stop()
                } catch {
                    self?.state = .failed(String(describing: error))
                }
                self?.task = nil
                if self?.state == .running { self?.state = .stopped }
            }

            // Keep the popover in step with every store change, including uploads, copies and
            // withdraws made from a browser — otherwise remote activity never shows in the menu bar.
            changesTask = Task { [weak self] in
                let changes = await store.changes()
                await self?.refresh()
                for await _ in changes {
                    await self?.refresh()
                }
            }
        } catch {
            state = .failed(String(describing: error))
        }
    }

    func stop() {
        outboxWatcher?.stop()
        outboxWatcher = nil
        changesTask?.cancel()
        changesTask = nil
        task?.cancel()
        task = nil
        store = nil
        state = .stopped
    }

    func shareText(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let store else { return }
        Task {
            _ = try? await store.shareText(text)
            await refresh()
        }
    }

    /// Offers files dropped on the menu bar icon by reference: each becomes a `.fileRef` share holding
    /// a bookmark to the original, so nothing is copied (CONCEPT.md "Dropping onto the menu bar icon").
    /// A file that can't be read or bookmarked is skipped.
    func shareFiles(_ urls: [URL]) {
        guard let store else { return }
        let files: [(bookmark: Data, title: String, size: Int64?, contentType: String?)] =
            urls.compactMap { url in
                guard let bookmark = try? url.bookmarkData(options: []) else { return nil }
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
                let size = values?.fileSize.map(Int64.init)
                let contentType = values?.contentType?.preferredMIMEType
                return (bookmark, url.lastPathComponent, size, contentType)
            }
        guard !files.isEmpty else { return }
        Task {
            for file in files {
                _ = try? await store.shareFile(bookmark: file.bookmark, title: file.title,
                                               size: file.size, contentType: file.contentType)
            }
            await refresh()
        }
    }

    /// Withdraws a share from the popover (logged as a `revoked` event by the Mac).
    func withdraw(_ id: UUID) {
        guard let store else { return }
        Task {
            _ = try? await store.revoke(id)
            await refresh()
        }
    }

    /// Marks everything currently in the inbox as seen and clears the badge. Called when the popover
    /// opens.
    func markSeen() {
        seenIDs = Set(recentItems.map(\.id))
        unseenCount = 0
    }

    private func refresh() async {
        guard let store else { return }
        let entries = (try? await store.log()) ?? []
        recentItems = entries.map { entry in
            let share = entry.share
            let revoked = share.revokedAt != nil
            switch share.kind {
            case .text:
                return RecentItem(id: share.id, content: .text(share.text ?? ""), revoked: revoked)
            case .upload, .fileRef:
                return RecentItem(id: share.id,
                                  content: .file(name: share.title ?? "file", size: share.size,
                                                 path: Self.localPath(for: share)),
                                  revoked: revoked)
            }
        }

        // Badge: count shares not yet seen. The first refresh primes the seen set so pre-existing
        // items don't light up the badge at launch.
        let currentIDs = Set(recentItems.map(\.id))
        if let seen = seenIDs {
            unseenCount = currentIDs.subtracting(seen).count
        } else {
            seenIDs = currentIDs
            unseenCount = 0
        }
    }

    /// The on-disk path a file share serves from: the stored copy for an upload, or the bookmark
    /// resolved back to the original for a reference. The app is not sandboxed, so a plain bookmark
    /// resolves without security-scoped access.
    private static func localPath(for share: Share) -> String? {
        switch share.kind {
        case .upload:
            return share.storedPath
        case .fileRef:
            guard let data = share.bookmark else { return nil }
            var stale = false
            return (try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil,
                             bookmarkDataIsStale: &stale))?.path
        case .text:
            return nil
        }
    }

    // MARK: - Paths and resources

    static func applicationSupportDirectory() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory,
                                               in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appending(path: "shareparty")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The port is drawn once from the IANA dynamic range and stored in `UserDefaults`, so every later
    /// launch serves the same URL.
    private static func persistentPort() -> Int {
        let key = "serverPort"
        let defaults = UserDefaults.standard
        let stored = defaults.integer(forKey: key)
        if (1024...65535).contains(stored) { return stored }
        let chosen = Int.random(in: 49152...65535)
        defaults.set(chosen, forKey: key)
        return chosen
    }

    /// The single-page web UI from the bundle's `Web/` folder.
    static func bundleWeb() throws -> InMemoryWebProvider {
        let types = [
            "html": "text/html; charset=utf-8",
            "js": "text/javascript; charset=utf-8",
            "css": "text/css; charset=utf-8",
        ]
        var assets: [String: WebAsset] = [:]
        for file in ["index.html", "app.js", "style.css"] {
            guard let url = Bundle.main.url(forResource: file, withExtension: nil, subdirectory: "Web") else {
                throw CocoaError(.fileNoSuchFile)
            }
            let ext = (file as NSString).pathExtension
            assets[file] = WebAsset(data: Array(try Data(contentsOf: url)),
                                    contentType: types[ext] ?? "application/octet-stream")
        }
        return InMemoryWebProvider(assets)
    }
}
