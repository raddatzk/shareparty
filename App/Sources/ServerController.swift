import AppKit
import Crypto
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

    /// A recent share for the popover inbox: text to copy, or a file to reveal, drag out and delete.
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

    /// The HTTPS port the server is bound to: the fixed port (default 8443), or in automatic mode the
    /// kernel-chosen one — 0 until the server has bound. Changeable from Settings.
    private(set) var port: Int

    /// The opt-in internet path through Tailscale Funnel (CONCEPT.md "Reachability and the internet path").
    enum FunnelState: Equatable {
        case off
        /// Wanted, but the server isn't running yet; turned on once it has bound.
        case waitingForServer
        case working
        case on(url: String)
        /// Tailscale is missing, not connected, or doesn't allow Funnel on this node.
        case unavailable(String)
        case failed(String)
    }

    private(set) var funnelState: FunnelState = .off

    /// The public URL while Funnel is on, else nil.
    var funnelURL: String? { if case let .on(url) = funnelState { url } else { nil } }

    /// Whether the Mac owner wants the internet path. Persisted (`funnelEnabled`): when set, Funnel is
    /// turned on at every start (pointing at the port then bound) and always off when the app quits.
    private(set) var funnelEnabled: Bool
    /// True once the owner has confirmed the exposure (turned the internet path on from Settings at
    /// least once); from then on the popover offers a quick on/off switch for it.
    private(set) var funnelConfirmed: Bool
    /// When shareparty turns itself off — the server and the internet path with it (CONCEPT.md
    /// "Automatic off") — or nil. One clock for both: it starts when the owner turns the server or the
    /// internet path on; restarts for a settings change keep it. Persisted, so a deadline that passes
    /// while the app isn't running still drops the internet path at the next launch.
    private(set) var offAt: Date?
    /// Minutes after which shareparty turns itself off; 0 = never. Persisted.
    private(set) var autoOffMinutes: Int

    /// Upload size cap (CONCEPT.md "Still to decide" leaves the exact value open; 2 GiB for now).
    static let maxUploadBytes = 2 << 30

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var changesTask: Task<Void, Never>?
    @ObservationIgnored private var store: Store?
    @ObservationIgnored private var outboxWatcher: OutboxWatcher?
    @ObservationIgnored private let credentials: Credentials
    @ObservationIgnored private let contentKeys: ContentKeyStore
    /// Funnel operations run one after another, each waiting for the previous one, so a quick
    /// on/off/on or a restart can never interleave CLI calls.
    @ObservationIgnored private var funnelOperation: Task<Void, Never>?
    /// The pending automatic-off timer (see `offAt`) and its warning notification.
    @ObservationIgnored private var offTimer: Task<Void, Never>?
    @ObservationIgnored private let notifier = AutoOffNotifier()

    /// Host names/addresses the server is reachable at (without the port). Combined with `port` to
    /// build `addresses`; recomputed when the bound port becomes known.
    @ObservationIgnored private var hostNames: [String] = []

    init() {
        self.credentials = Credentials(store: Self.secretStore())
        self.contentKeys = ContentKeyStore(store: Self.secretStore())
        self.needsSetup = ((try? credentials.hasPassword()) ?? false) == false
        // In automatic mode the real port is only known once the server has bound (port 0 until then).
        self.port = Self.portMode == .fixed ? Self.fixedPort : 0

        let defaults = UserDefaults.standard
        Self.migrateAutoOff(defaults)
        let minutes = defaults.object(forKey: Keys.autoOffMinutes) == nil
            ? Self.defaultAutoOffMinutes : defaults.integer(forKey: Keys.autoOffMinutes)
        self.autoOffMinutes = minutes
        let wasEnabled = defaults.bool(forKey: Keys.funnelEnabled)
        // A deadline that ran out while the app wasn't running turns the internet path off for good; a
        // pending one is kept, so relaunching (e.g. at login) doesn't extend the public window.
        let resumed = AutoOff.resume(wanted: wasEnabled, offAt: defaults.object(forKey: Keys.offAt) as? Date,
                                     minutes: minutes, now: .now)
        self.funnelEnabled = resumed.wanted
        self.offAt = resumed.offAt
        self.funnelConfirmed = defaults.bool(forKey: Keys.funnelConfirmed) || wasEnabled
        self.funnelState = resumed.wanted ? .waitingForServer : .off
        defaults.set(resumed.wanted, forKey: Keys.funnelEnabled)
        notifier.onKeepOn = { [weak self] in self?.resetAutoOff() }
        scheduleAutoOff()
        // The store is opened right away, independent of the server, so the popover and activity
        // window show (and can delete) what was shared while the server is off. If it can't be
        // opened here, `start()` tries again and reports the error.
        _ = try? openStore()
    }

    #if DEBUG
    /// Made-up state for RenderSelfTest: no Keychain, no store, no server.
    init(sample state: State, needsSetup: Bool = false, items: [RecentItem] = [], offAt: Date? = nil,
         funnel: FunnelState = .off, funnelConfirmed: Bool = true) {
        credentials = Credentials(store: InMemorySecretStore())
        contentKeys = ContentKeyStore(store: InMemorySecretStore())
        self.state = state
        self.needsSetup = needsSetup
        self.offAt = offAt
        self.funnelConfirmed = funnelConfirmed
        recentItems = items
        port = 8443
        autoOffMinutes = 60
        funnelState = funnel
        funnelEnabled = funnel != .off
        addresses = ["https://mac.local:8443/"]
        fingerprint = Array(repeating: "AB:CD", count: 16).joined(separator: ":")
    }
    #endif

    /// Opens the store once and keeps it for the app's lifetime (not tied to the server), together
    /// with the task that keeps `recentItems` in step with every store change.
    private func openStore() throws -> Store {
        if let store { return store }
        let support = try Self.applicationSupportDirectory()
        let store = try Store(url: support.appending(path: "shareparty.sqlite"),
                              macDeviceName: Host.localName)
        self.store = store
        // Keep the popover in step with every store change, including uploads, copies and
        // deletes made from a browser — otherwise remote activity never shows in the menu bar.
        changesTask = Task { [weak self] in
            let changes = await store.changes()
            await self?.refresh()
            for await _ in changes {
                await self?.refresh()
            }
        }
        return store
    }

    private enum Keys {
        static let funnelEnabled = "funnelEnabled"
        static let funnelConfirmed = "funnelConfirmed"
        static let offAt = "autoOffAt"
        static let autoOffMinutes = "autoOffMinutes"
    }

    /// shareparty turns itself off after an hour unless the owner chooses otherwise.
    static let defaultAutoOffMinutes = 60

    /// 0.3.3 had separate clocks for the server and the internet path; carry over a server duration the
    /// owner chose and the internet path's pending deadline, then drop the old keys.
    private static func migrateAutoOff(_ defaults: UserDefaults) {
        if defaults.object(forKey: Keys.autoOffMinutes) == nil {
            let server = defaults.integer(forKey: "serverAutoOffMinutes")
            if server > 0 { defaults.set(server, forKey: Keys.autoOffMinutes) }
        }
        if defaults.object(forKey: Keys.offAt) == nil, let old = defaults.object(forKey: "funnelOffAt") as? Date {
            defaults.set(old, forKey: Keys.offAt)
        }
        for key in ["serverAutoOffMinutes", "funnelAutoOffMinutes", "funnelOffAt"] {
            defaults.removeObject(forKey: key)
        }
    }

    var isRunning: Bool { state == .running }

    /// The line under the name in the popover and at the top of the right-click menu.
    var statusText: String {
        if needsSetup { return String(localized: "Set a password to start") }
        switch state {
        case .stopped: return String(localized: "Off")
        case .starting: return String(localized: "Starting…")
        case .failed: return String(localized: "Error")
        case .running:
            let isPublic = funnelURL != nil
            guard let offAt else {
                return isPublic ? String(localized: "On · public") : String(localized: "On")
            }
            let time = offAt.formatted(date: .omitted, time: .shortened)
            return isPublic ? String(localized: "On until \(time) · public") : String(localized: "On until \(time)")
        }
    }

    /// Why the internet path does not work although it is wanted, or nil.
    var funnelProblem: String? {
        switch funnelState {
        case .unavailable(let reason), .failed(let reason): reason
        case .off, .waitingForServer, .working, .on: nil
        }
    }

    func toggle() {
        switch state {
        case .running, .starting: stop()
        case .stopped, .failed: start()
        }
    }

    /// Sets the password remote browsers use, then starts the server. Called from the first-run card.
    func completeSetup(password: String) throws {
        try credentials.setPassword(password)
        try? contentKeys.provision(password: password)
        needsSetup = false
        start()
    }

    func start() {
        guard task == nil, !needsSetup else { return }
        state = .starting
        do {
            let store = try openStore()
            let interfaces = Host.ipv4Interfaces().filter { !$0.isTunnel }
            let certStore = CertificateStore(store: Self.secretStore())
            let ca = try certStore.loadOrCreateCA(commonName: "shareparty CA (\(Host.localName))")
            let dnsNames = ["\(Host.localName).local", "localhost"]
            let identity = try certStore.serverIdentity(
                from: ca,
                dnsNames: dnsNames,
                ipv4: interfaces.map(\.bytes) + [[127, 0, 0, 1]]
            )
            let uploads = Uploads(directory: try Self.inboxDirectory(),
                                  maxBytes: Self.maxUploadBytes)
            // Fixed mode binds the saved port (default 8443); automatic mode binds 0 and lets the
            // kernel choose, then learns the real port from the server's onBound callback.
            let bindPort = Self.portMode == .fixed ? Self.fixedPort : 0
            self.port = Self.portMode == .fixed ? Self.fixedPort : 0
            let server = SharepartyServer(
                store: store,
                web: try Self.bundleWeb(),
                credentials: credentials,
                configuration: .init(port: bindPort, tls: identity, uploads: uploads,
                                     encryption: Self.loadEncryption(contentKeys))
            )

            self.hostNames = ["\(Host.localName).local"] + interfaces.map(\.address)
            self.fingerprint = try ca.fingerprint
            recomputeAddresses()
            self.state = .running
            // A fresh start by the owner starts the automatic-off clock; a restart keeps it running.
            if offAt == nil {
                offAt = AutoOff.deadline(minutes: autoOffMinutes, from: .now)
                scheduleAutoOff()
            }

            // Import files handed over by the sandboxed Share Extension through the App Group outbox.
            let watcher = OutboxWatcher(store: store, uploads: uploads) { [weak self] in
                Task { @MainActor in await self?.refresh() }
            }
            watcher.start()
            self.outboxWatcher = watcher

            task = Task { [weak self] in
                do {
                    try await server.run(onBound: { [weak self] boundPort in
                        await self?.setResolvedPort(boundPort)
                    })
                } catch is CancellationError {
                    // expected on stop()
                } catch {
                    self?.state = .failed(String(describing: error))
                    // Don't leave the public path pointing at a server that died.
                    if let self, self.funnelState != .off { self.syncFunnel(serverPort: nil) }
                }
                self?.task = nil
                if self?.state == .running { self?.state = .stopped }
            }
        } catch {
            state = .failed(String(describing: error))
        }
    }

    /// Stops the server for the owner (toggle, automatic off): also ends its automatic-off clock.
    func stop() {
        teardown()
        offAt = nil
        scheduleAutoOff()
    }

    /// Stops the server without touching the automatic-off clock (used by `restart`).
    private func teardown() {
        // The public path must never point at a server that isn't running.
        if funnelState != .off { syncFunnel(serverPort: nil) }
        outboxWatcher?.stop()
        outboxWatcher = nil
        task?.cancel()
        task = nil
        // The store and its change feed stay open: the shares remain visible while the server is off.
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

    /// Hard-deletes a share from the popover: removes it and its events from the log entirely, and for
    /// an upload also deletes the stored file. A `.fileRef` only drops the reference — the original file
    /// is never touched. This is the single destructive action (CONCEPT.md note on the deviation
    /// from the always-logged principle); a browser deletes the same way (`DELETE /api/shares/:id`).
    func delete(_ id: UUID) {
        guard let store else { return }
        Task {
            if let share = try? await store.delete(id),
               share.kind == .upload, let path = share.storedPath {
                Uploads.removeStoredFile(at: path)
            }
            await refresh()
        }
    }

    /// Marks everything currently in the inbox as seen and clears the badge. Called when the popover
    /// opens.
    func markSeen() {
        seenIDs = Set(recentItems.map(\.id))
        unseenCount = 0
    }

    // MARK: - Settings

    /// The folder uploaded files land in. Shown in Settings and changeable there; defaults to
    /// `Application Support/shareparty/inbox` (CONCEPT.md "Storage locations").
    var inboxPath: String { (try? Self.inboxDirectory().path) ?? "" }

    /// Whether the current password matches — used by Settings to confirm a password change.
    func verifyPassword(_ password: String) -> Bool {
        ((try? credentials.verify(password)) ?? false)
    }

    enum SettingsError: LocalizedError {
        case wrongCurrentPassword
        case passwordTooShort

        var errorDescription: String? {
            switch self {
            case .wrongCurrentPassword: String(localized: "The current password is not correct.")
            case .passwordTooShort: String(localized: "The new password must be at least 8 characters.")
            }
        }
    }

    /// Changes the login password after confirming the current one. Existing browser sessions keep
    /// their cookie; the new password only applies to the next login.
    func changePassword(current: String, new: String) throws {
        guard verifyPassword(current) else { throw SettingsError.wrongCurrentPassword }
        guard new.count >= 8 else { throw SettingsError.passwordTooShort }
        try credentials.setPassword(new)
        // Keep the browser-facing wrapped content key in step with the new password, so a browser that
        // logs in with it can still unwrap. The content key itself is unchanged.
        if (try? contentKeys.hasKey()) == true { try? contentKeys.provision(password: new) }
    }

    enum PortMode: String { case fixed, automatic }

    /// Whether the port is fixed (default 8443) or chosen by the kernel at each start. Persisted.
    static var portMode: PortMode {
        PortMode(rawValue: UserDefaults.standard.string(forKey: "portMode") ?? "") ?? .fixed
    }
    var portMode: PortMode { Self.portMode }

    /// The fixed port used in fixed mode (CONCEPT.md "Setup and reachability"). Defaults to 8443.
    static var fixedPort: Int {
        let stored = UserDefaults.standard.integer(forKey: "fixedPort")
        return (1024...65535).contains(stored) ? stored : 8443
    }
    var fixedPort: Int { Self.fixedPort }

    /// Pins the server to a fixed port and restarts it there. The value is persisted, so later launches
    /// reuse it. If the port is already in use the restart fails and `state` becomes `.failed` — the
    /// status item then points the user to Settings. No-op for an out-of-range port.
    func setFixedPort(_ newPort: Int) {
        guard (1024...65535).contains(newPort) else { return }
        UserDefaults.standard.set(PortMode.fixed.rawValue, forKey: "portMode")
        UserDefaults.standard.set(newPort, forKey: "fixedPort")
        restart()
    }

    /// Lets the kernel pick a free port at each start (binds port 0) and restarts the server. The URL
    /// changes accordingly and is shown once the server has bound.
    func setAutomaticPort() {
        UserDefaults.standard.set(PortMode.automatic.rawValue, forKey: "portMode")
        restart()
    }

    /// Called by the server once it has bound, with the port actually in use (the kernel-chosen one in
    /// automatic mode). Updates the reachable URLs to match.
    private func setResolvedPort(_ boundPort: Int) {
        port = boundPort
        recomputeAddresses()
        // Point Funnel at the port actually bound — or clean up a handler left behind by a crash.
        syncFunnel(serverPort: boundPort)
    }

    /// Rebuilds `addresses` from the current host names and port. Empty until a port is known (port 0
    /// in automatic mode, before the server has bound).
    private func recomputeAddresses() {
        guard port > 0 else { addresses = []; return }
        addresses = hostNames.map { "https://\($0):\(port)/" }
    }

    /// Points the inbox at a new folder and restarts the server so later uploads land there. Existing
    /// files stay where they are and remain downloadable (their stored path is absolute); only new
    /// uploads use the new folder.
    func changeInboxDirectory(_ url: URL) {
        UserDefaults.standard.set(url.path, forKey: "inboxDirectory")
        restart()
    }

    /// Stops and restarts the running server (used after a port or inbox-folder change). A short gap
    /// lets the listening socket close before rebinding, which matters when the port is unchanged.
    private func restart() {
        guard isRunning || state == .starting else { return }
        teardown()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            if task == nil, !needsSetup { start() }
        }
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
                                  content: .file(name: share.title ?? String(localized: "file"), size: share.size,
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

    // MARK: - Content encryption

    /// Whether payloads are encrypted on the wire (CONCEPT.md "Content encryption"). Persisted;
    /// applied at the next (re)start by `loadEncryption`.
    static var contentEncryptionEnabled: Bool { UserDefaults.standard.bool(forKey: "contentEncryptionEnabled") }
    var contentEncryptionEnabled: Bool { Self.contentEncryptionEnabled }

    /// The encryption config for the server: the content key and its wrapped copy when the layer is on
    /// and a key has been provisioned, else nil (off).
    private static func loadEncryption(_ keys: ContentKeyStore) -> ContentEncryption? {
        guard contentEncryptionEnabled, let key = try? keys.contentKey(),
              let wrapped = try? keys.wrappedKey() else { return nil }
        return ContentEncryption(key: key, wrappedKey: wrapped)
    }

    /// Turns content encryption on. Needs the login password: it mints the content key if necessary and
    /// (re)wraps it under the password so the browser can unwrap it. Restarts the server to apply.
    func enableContentEncryption(password: String) throws {
        guard verifyPassword(password) else { throw SettingsError.wrongCurrentPassword }
        try contentKeys.provision(password: password)
        UserDefaults.standard.set(true, forKey: "contentEncryptionEnabled")
        restart()
    }

    /// Turns content encryption off and restarts. The key stays in the Keychain, so turning it back on
    /// later keeps earlier ciphertext readable.
    func disableContentEncryption() {
        UserDefaults.standard.set(false, forKey: "contentEncryptionEnabled")
        restart()
    }

    // MARK: - Tailscale Funnel

    /// Turns the internet path on or off and remembers the choice. Turning it on starts the automatic-off
    /// clock, and starts the server too if it is off — the public address is useless without it.
    func setFunnelEnabled(_ enabled: Bool) {
        funnelEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.funnelEnabled)
        if enabled, !funnelConfirmed {
            funnelConfirmed = true
            UserDefaults.standard.set(true, forKey: Keys.funnelConfirmed)
        }
        // The automatic-off clock keeps running (starting the server below starts it if it was off).
        syncFunnel(serverPort: isRunning && port > 0 ? port : nil)
        if enabled, task == nil, !needsSetup { start() }
    }

    // MARK: - Automatic off

    /// How long shareparty stays on; counts from now if it is on.
    func setAutoOff(minutes: Int) {
        autoOffMinutes = max(0, minutes)
        UserDefaults.standard.set(autoOffMinutes, forKey: Keys.autoOffMinutes)
        resetAutoOff()
    }

    /// Starts the automatic-off clock over from now (the popover's and Settings' reset, and the
    /// notification's "Keep on"). No-op while the server is off.
    func resetAutoOff() {
        guard isRunning || state == .starting else { return }
        offAt = AutoOff.deadline(minutes: autoOffMinutes, from: .now)
        scheduleAutoOff()
    }

    /// (Re)arms the timer for `offAt`, persists the deadline and schedules the warning notification.
    /// When it fires, the internet path is dropped (so it doesn't come back with the next start) and the
    /// server stops. The continuous clock keeps counting while the Mac sleeps, so a deadline passed
    /// during sleep fires right after wake.
    private func scheduleAutoOff() {
        UserDefaults.standard.set(offAt, forKey: Keys.offAt)
        notifier.schedule(offAt: offAt)
        offTimer?.cancel()
        guard let deadline = offAt else { offTimer = nil; return }
        offTimer = Task { @MainActor [weak self] in
            let delay = max(0, deadline.timeIntervalSinceNow)
            try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(1), clock: .continuous)
            guard !Task.isCancelled, let self, self.offAt == deadline else { return }
            if self.funnelEnabled { self.setFunnelEnabled(false) }
            if self.isRunning || self.state == .starting {
                self.stop()
            } else {
                self.offAt = nil
                self.scheduleAutoOff()
            }
        }
    }

    /// Brings Funnel in line with the wanted state: on for `serverPort` when enabled and the server is
    /// up, off otherwise. Turning off only ever removes shareparty's own handler.
    private func syncFunnel(serverPort: Int?) {
        let wanted = funnelEnabled
        if wanted, serverPort == nil { funnelState = .waitingForServer }
        else if wanted { funnelState = .working }
        else if funnelState != .off { funnelState = .working }

        let previous = funnelOperation
        funnelOperation = Task { [weak self] in
            await previous?.value
            let next = await Self.applyFunnel(wanted: wanted, serverPort: serverPort)
            // A later call may have changed what's wanted; only the newest operation's result counts.
            guard let self, self.funnelEnabled == wanted else { return }
            if wanted, serverPort == nil { self.funnelState = .waitingForServer } else { self.funnelState = next }
        }
    }

    private nonisolated static func applyFunnel(wanted: Bool, serverPort: Int?) async -> FunnelState {
        guard let funnel = TailscaleFunnel.locate() else {
            return wanted ? .unavailable(String(localized: "Tailscale is not installed.")) : .off
        }
        guard wanted, let serverPort else {
            do { try await funnel.disable(); return .off }
            catch { return .failed(String(localized: "Could not turn Funnel off: \(error.localizedDescription)")) }
        }
        switch await funnel.availability() {
        case .notInstalled:
            return .unavailable(String(localized: "Tailscale is not installed."))
        case .notRunning(let reason):
            return .unavailable(reason)
        case .notPermitted:
            return .unavailable(String(localized: "This tailnet doesn't allow Funnel for this Mac on port 443. Enable Funnel and HTTPS in the Tailscale admin console."))
        case .available(let url):
            do {
                try await funnel.enable(port: serverPort)
                return .on(url: url)
            } catch {
                return .failed(error.localizedDescription)
            }
        }
    }

    /// Called when the app quits: removes shareparty's Funnel handler synchronously, so the public URL
    /// stops answering together with the app. The persisted wish stays, so the next launch turns it
    /// on again.
    func shutdown() {
        stop()
        TailscaleFunnel.locate()?.disableBlocking()
    }

    // MARK: - Secrets

    /// The keychain access group the Developer ID provisioning profile grants (CONCEPT.md "Secrets and
    /// the Keychain").
    static let keychainAccessGroup = "MDQY93XVHF.me.raddatz.shareparty"

    /// Where the password hash, CA, server certificate and content key live: the data-protection
    /// keychain (no password prompts, whatever the build), with secrets moved over from the login
    /// keychain on first read. A build without the provisioning profile stays on the login keychain.
    static func secretStore() -> any SecretStore {
        MigratingSecretStore(primary: KeychainSecretStore(backend: .dataProtection(accessGroup: keychainAccessGroup)),
                             legacy: KeychainSecretStore(backend: .legacy))
    }

    // MARK: - Paths and resources

    static func applicationSupportDirectory() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory,
                                               in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appending(path: "shareparty")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The folder uploads are stored in: a custom one chosen in Settings (`inboxDirectory` default), or
    /// `Application Support/shareparty/inbox`. Created if missing.
    static func inboxDirectory() throws -> URL {
        let url: URL
        if let stored = UserDefaults.standard.string(forKey: "inboxDirectory"), !stored.isEmpty {
            url = URL(fileURLWithPath: stored, isDirectory: true)
        } else {
            url = try applicationSupportDirectory().appending(path: "inbox")
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The single-page web UI from the bundle's `Web/` folder.
    static func bundleWeb() throws -> InMemoryWebProvider {
        let types = [
            "html": "text/html; charset=utf-8",
            "js": "text/javascript; charset=utf-8",
            "css": "text/css; charset=utf-8",
        ]
        var assets: [String: WebAsset] = [:]
        for file in ["index.html", "i18n.js", "app.js", "style.css", "crypto.js", "sw.js"] {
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
