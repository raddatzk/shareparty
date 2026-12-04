import AppKit
import Foundation
import Observation
import SharepartyCore
import SharepartyServer

/// Owns the embedded HTTP server and the store, and exposes their state to the SwiftUI popover.
/// The server runs in-process and shares the service layer with the UI (CONCEPT.md "Architecture").
///
/// Scaffold limitations (TODO for v0.1): the local CA is generated fresh on each launch instead of
/// living in the Keychain, so the browser warning's certificate changes between launches; the server
/// certificate is not reissued when the LAN IPs change while running; there is no login yet.
@MainActor
@Observable
final class ServerController {
    enum State: Equatable {
        case stopped
        case starting
        case running
        case failed(String)
    }

    private(set) var state: State = .stopped
    private(set) var addresses: [String] = []
    private(set) var fingerprint: String = ""
    private(set) var recentTexts: [String] = []

    let port = 8443

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var store: Store?

    var isRunning: Bool { state == .running }

    func toggle() {
        switch state {
        case .running, .starting: stop()
        case .stopped, .failed: start()
        }
    }

    func start() {
        guard task == nil else { return }
        state = .starting
        do {
            let support = try Self.applicationSupportDirectory()
            let store = try Store(url: support.appending(path: "shareparty.sqlite"),
                                  macDeviceName: Host.localName)
            let interfaces = Host.ipv4Interfaces().filter { !$0.isTunnel }
            let ca = try LocalCA.create(commonName: "shareparty CA (\(Host.localName))")
            let dnsNames = ["\(Host.localName).local", "localhost"]
            let identity = try ca.issueServerIdentity(
                dnsNames: dnsNames,
                ipv4: interfaces.map(\.bytes) + [[127, 0, 0, 1]]
            )
            let server = SharepartyServer(
                store: store,
                web: try Self.bundleWeb(),
                configuration: .init(port: port, tls: identity)
            )

            self.store = store
            self.addresses = (["\(Host.localName).local"] + interfaces.map(\.address))
                .map { "https://\($0):\(port)/" }
            self.fingerprint = try ca.fingerprint
            self.state = .running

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
            Task { await refresh() }
        } catch {
            state = .failed(String(describing: error))
        }
    }

    func stop() {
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

    private func refresh() async {
        guard let store else { return }
        let entries = (try? await store.log()) ?? []
        recentTexts = entries.compactMap(\.share.text)
    }

    // MARK: - Paths and resources

    static func applicationSupportDirectory() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory,
                                               in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appending(path: "shareparty")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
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
