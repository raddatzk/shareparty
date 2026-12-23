import Foundation

/// Opt-in internet path through Tailscale Funnel (CONCEPT.md "Reachability and the internet path").
/// Drives the installed `tailscale` CLI: Funnel's public HTTPS port 443 is pointed at the local server
/// (`https+insecure://127.0.0.1:<port>`, the server's own certificate is self-signed) and turned off
/// again when the app stops. Tailscale's ingress relays the still-encrypted connection to this Mac,
/// where `tailscaled` terminates TLS with a real certificate for the node's `*.ts.net` name and proxies
/// to the local server; that sees the request from `127.0.0.1` with the real client in `X-Forwarded-For`.
///
/// shareparty only ever touches a 443 handler it owns (one that proxies to `https+insecure://127.0.0.1:…`);
/// if 443 already serves something else, enabling is refused instead of clobbering it.
public struct TailscaleFunnel: Sendable {
    /// The public port. Funnel only allows 443, 8443 and 10000; 443 gives a URL without a port.
    public static let publicPort = 443

    public enum Availability: Equatable, Sendable {
        /// Funnel can be used; `url` is the public address it will have.
        case available(url: String)
        case notInstalled
        /// Tailscale is installed but not connected (logged out, stopped, …).
        case notRunning(String)
        /// The tailnet's policy doesn't grant this node Funnel (or HTTPS certificates) on port 443.
        case notPermitted
    }

    /// Who currently answers on the public port.
    public enum Target: Equatable, Sendable {
        case none
        /// shareparty's own handler, proxying to the local server on `port`.
        case ours(port: Int)
        /// Something else the user set up; never touched.
        case foreign(String)
    }

    // Messages use the app's string catalog (String(localized:) looks in the main bundle; scripts/strings.py
    // finds them here). Interpolate only Strings, so that the key gets a %@.
    public struct Failure: Error, LocalizedError, Equatable, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    let executable: URL

    public init(executable: URL) { self.executable = executable }

    /// The CLI, when Tailscale is installed. Prefers a real `tailscale` CLI (the app's "Install CLI"
    /// shim at `/usr/local/bin`, or Homebrew's binary) over the Mac app's combined binary: that one
    /// runs as the GUI unless the environment looks like a shell launch (see `runBlocking`), so it is
    /// only the last resort.
    public static func locate() -> TailscaleFunnel? {
        let candidates = [
            "/usr/local/bin/tailscale",
            "/opt/homebrew/bin/tailscale",
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        ]
        return candidates
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { TailscaleFunnel(executable: URL(fileURLWithPath: $0)) }
    }

    // MARK: - Operations

    /// Whether Funnel can be used on this node, and the public URL it would have.
    public func availability() async -> Availability {
        guard let result = try? await run(["status", "--json"]), result.status == 0 else {
            return .notRunning(String(localized: "Tailscale is not responding."))
        }
        return Self.parseAvailability(statusJSON: result.stdout)
    }

    /// What currently answers on the public port.
    public func currentTarget() async throws -> Target {
        let result = try await run(["funnel", "status", "--json"])
        guard result.status == 0 else { throw Failure(result.errorText) }
        return Self.parseTarget(serveConfigJSON: result.stdout)
    }

    /// Points Funnel's public port at the local server on `port`. Refuses if the port already serves
    /// something that isn't shareparty's; replaces shareparty's own handler (e.g. after a port change).
    public func enable(port: Int) async throws {
        switch try await currentTarget() {
        case .foreign(let what):
            throw Failure(String(localized: "Port 443 of this Tailscale node already serves \(what). Turn that off first."))
        case .ours(let current) where current == port:
            return
        case .ours:
            try await disableOwn()
        case .none:
            break
        }
        let result = try await run(["funnel", "--bg", "--yes", "--https=\(Self.publicPort)",
                                    Self.proxyTarget(port: port)])
        guard result.status == 0 else { throw Failure(result.errorText) }
    }

    /// Turns Funnel off, but only if the public port is shareparty's own handler.
    public func disable() async throws {
        guard case .ours = try await currentTarget() else { return }
        try await disableOwn()
    }

    /// Synchronous variant of `disable()` for app termination, where there is no time for async work.
    /// Gives up after `timeout` seconds per CLI call.
    public func disableBlocking(timeout: TimeInterval = 3) {
        guard let status = try? Self.runBlocking(executable, ["funnel", "status", "--json"], timeout: timeout),
              status.status == 0,
              case .ours = Self.parseTarget(serveConfigJSON: status.stdout)
        else { return }
        _ = try? Self.runBlocking(executable, Self.offArguments, timeout: timeout)
    }

    private func disableOwn() async throws {
        let result = try await run(Self.offArguments)
        guard result.status == 0 else { throw Failure(result.errorText) }
    }

    static let offArguments = ["funnel", "--https=\(publicPort)", "off"]

    static func proxyTarget(port: Int) -> String { "https+insecure://127.0.0.1:\(port)" }

    // MARK: - Parsing (pure, tested)

    /// Reads `tailscale status --json`: the node must be running, hold the `funnel` and `https`
    /// capabilities, and be allowed to funnel port 443.
    static func parseAvailability(statusJSON: Data) -> Availability {
        guard let root = try? JSONSerialization.jsonObject(with: statusJSON) as? [String: Any] else {
            return .notRunning(String(localized: "Unexpected answer from Tailscale."))
        }
        let backend = root["BackendState"] as? String ?? ""
        guard backend == "Running" else {
            return .notRunning(backend.isEmpty ? String(localized: "Tailscale is not connected.") : String(localized: "Tailscale is \(backend)."))
        }
        guard let me = root["Self"] as? [String: Any],
              let dnsName = (me["DNSName"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: ".")),
              !dnsName.isEmpty
        else { return .notRunning(String(localized: "Tailscale has no name for this Mac yet.")) }

        var caps = Set(me["Capabilities"] as? [String] ?? [])
        if let capMap = me["CapMap"] as? [String: Any] { caps.formUnion(capMap.keys) }
        guard caps.contains("funnel"), caps.contains("https") else { return .notPermitted }
        // The optional funnel-ports attribute narrows the allowed ports; without it the defaults apply.
        if let portsCap = caps.first(where: { $0.hasPrefix("https://tailscale.com/cap/funnel-ports?ports=") }) {
            let ports = portsCap.split(separator: "=").last.map { $0.split(separator: ",").map(String.init) } ?? []
            guard ports.contains(String(publicPort)) else { return .notPermitted }
        }
        return .available(url: "https://\(dnsName)/")
    }

    /// Reads `tailscale funnel status --json` (a serve config) and says who serves the public port.
    static func parseTarget(serveConfigJSON: Data) -> Target {
        guard let root = try? JSONSerialization.jsonObject(with: serveConfigJSON) as? [String: Any] else {
            return .none
        }
        let suffix = ":\(publicPort)"
        let web = (root["Web"] as? [String: Any] ?? [:]).filter { $0.key.hasSuffix(suffix) }
        var proxies: [String] = []
        var others: [String] = []
        for case let site as [String: Any] in web.values {
            for case let (path, handler as [String: Any]) in site["Handlers"] as? [String: Any] ?? [:] {
                if let proxy = handler["Proxy"] as? String, path == "/" {
                    proxies.append(proxy)
                } else {
                    others.append(path)
                }
            }
        }
        if proxies.count == 1, others.isEmpty, let port = ownPort(proxies[0]) {
            return .ours(port: port)
        }
        if let first = proxies.first { return .foreign(first) }
        if !others.isEmpty { return .foreign("content at \(others.sorted().joined(separator: ", "))") }
        // A raw TCP forward on 443 without a web handler.
        if let tcp = root["TCP"] as? [String: Any], tcp[String(publicPort)] != nil {
            return .foreign("a TCP forward")
        }
        return .none
    }

    /// The local port of a handler shareparty set up, or nil for any other target.
    static func ownPort(_ proxy: String) -> Int? {
        let prefix = "https+insecure://127.0.0.1:"
        guard proxy.hasPrefix(prefix) else { return nil }
        var rest = proxy.dropFirst(prefix.count)
        if rest.hasSuffix("/") { rest = rest.dropLast() }
        return Int(rest)
    }

    // MARK: - Process

    struct RunResult: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
        var timedOut = false

        /// What went wrong, for the UI. Keeps the CLI's own output: when Funnel still has to be enabled
        /// for the tailnet, that's where Tailscale prints the admin-console link to do it.
        var errorText: String {
            let text = [stderr, stdout]
                .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            if timedOut { return text.isEmpty ? String(localized: "Tailscale did not answer in time.") : String(localized: "Tailscale did not finish: \(text)") }
            let code = String(status)
            return text.isEmpty ? String(localized: "tailscale exited with status \(code).") : text
        }
    }

    /// Runs the CLI off the caller's thread. Each call is bounded: a CLI that waits for interactive
    /// consent (e.g. Funnel not yet enabled for the tailnet) is killed after `timeout` seconds.
    func run(_ arguments: [String], timeout: TimeInterval = 15) async throws -> RunResult {
        let executable = self.executable
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try Self.runBlocking(executable, arguments, timeout: timeout)
                })
            }
        }
    }

    static func runBlocking(_ executable: URL, _ arguments: [String], timeout: TimeInterval) throws -> RunResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        // The macOS Tailscale app ships one combined binary that launches the GUI unless it looks like
        // a shell/CLI invocation, which it decides from the presence of SHLVL/TERM — that is exactly
        // why the `/usr/local/bin/tailscale` shim is a `sh` wrapper (it sets SHLVL). A GUI-launched app
        // like shareparty hands its children a sparse environment with neither, so the binary would try
        // to open the GUI and print a non-JSON message with exit 0 ("Unexpected answer from Tailscale.").
        // Force CLI mode by making the child look shell-launched.
        var environment = ProcessInfo.processInfo.environment
        if environment["SHLVL"] == nil { environment["SHLVL"] = "1" }
        if environment["TERM"] == nil { environment["TERM"] = "dumb" }
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()

        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        defer { killer.cancel() }

        // Drain stderr concurrently so neither pipe can fill up and stall the process.
        nonisolated(unsafe) var errData = Data()
        let errDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            errDone.signal()
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        errDone.wait()
        process.waitUntilExit()

        let timedOut = process.terminationReason == .uncaughtSignal
        return RunResult(status: timedOut ? -1 : process.terminationStatus,
                         stdout: outData, stderr: errData, timedOut: timedOut)
    }
}
