import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTLS
import NIOCore
import NIOFoundationCompat
import NIOSSL
import X509

/// Request context that knows the client's address (for the console log).
struct SpikeContext: RequestContext, RemoteAddressRequestContext {
    var coreContext: CoreRequestContextStorage
    let remoteAddress: SocketAddress?

    init(source: ApplicationRequestContextSource) {
        self.coreContext = .init(source: source)
        self.remoteAddress = source.channel.remoteAddress
    }

    var clientIP: String { remoteAddress?.ipAddress ?? "?" }
}

/// Headers from CONCEPT.md "Hardening": strict CSP without inline script, nosniff.
struct SecurityHeaders<Context: RequestContext>: RouterMiddleware {
    func handle(_ request: Request, context: Context, next: (Request, Context) async throws -> Response) async throws -> Response {
        var response = try await next(request, context)
        response.headers[.contentSecurityPolicy] =
            "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"
        response.headers[HTTPField.Name("X-Content-Type-Options")!] = "nosniff"
        response.headers[HTTPField.Name("Referrer-Policy")!] = "no-referrer"
        if response.headers[.cacheControl] == nil { response.headers[.cacheControl] = "no-store" }
        return response
    }
}

/// One console line per request: time, client, method, path, status, browser.
struct AccessLog: RouterMiddleware {
    func handle(_ request: Request, context: SpikeContext, next: (Request, SpikeContext) async throws -> Response) async throws -> Response {
        let start = Date()
        do {
            let response = try await next(request, context)
            log(request, context, "\(response.status.code)", start)
            return response
        } catch let error as HTTPError {
            log(request, context, "\(error.status.code)", start)
            throw error
        } catch {
            log(request, context, "error: \(error)", start)
            throw error
        }
    }

    private func log(_ request: Request, _ context: SpikeContext, _ status: String, _ start: Date) {
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        print("[\(Clock.now)] \(context.clientIP) \(request.method) \(request.uri.path) → \(status) (\(ms) ms)")
    }
}

enum Clock {
    static var now: String { Date().formatted(date: .omitted, time: .standard) }
}

struct Report: Decodable {
    let test: String
    let ok: Bool
    let detail: String?
}

struct TextBody: Decodable {
    let text: String
}

@main
struct SpikeServer {
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0) // the console is the protocol: line by line, also when piped
        let port = option("--port").flatMap(Int.init) ?? 8443
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let out = URL(fileURLWithPath: option("--out") ?? "out", relativeTo: cwd).standardizedFileURL
        let uploads = out.appending(path: "uploads")
        try FileManager.default.createDirectory(at: uploads, withIntermediateDirectories: true)

        // Certificates: CA kept across runs, server certificate fresh for the current addresses.
        let ca = try LocalCA.loadOrCreate(in: out)
        let host = Host.localName
        let interfaces = Host.ipv4Interfaces()
        let dnsNames = ["\(host).local", "localhost"]
        let server = try ca.issueServerCertificate(dnsNames: dnsNames, ipv4: interfaces.map(\.bytes) + [[127, 0, 0, 1]])
        let tls = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(try NIOSSLCertificate(bytes: Array(server.certificate.serializeAsPEM().pemString.utf8), format: .pem))],
            privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(server.key.pemRepresentation.utf8), format: .pem))
        )
        let caDER = try ca.der
        let fingerprint = try ca.fingerprint
        let urls = (["\(host).local"] + interfaces.map(\.address)).map { "https://\($0):\(port)/" }

        let web = try loadWeb()
        let store = Store()
        let router = Router(context: SpikeContext.self)
        router.add(middleware: AccessLog())
        router.add(middleware: SecurityHeaders())

        // Static page
        for (path, file) in [("/", "index.html"), ("/app.js", "app.js"), ("/style.css", "style.css")] {
            router.get(RouterPath(path)) { _, _ in
                guard let asset = web[file] else { throw HTTPError(.notFound) }
                return Response(status: .ok, headers: [.contentType: asset.type], body: .init(byteBuffer: ByteBuffer(data: asset.data)))
            }
        }

        router.get("/api/info") { _, _ in
            let info: [String: [String]] = [
                "urls": urls,
                "interfaces": interfaces.map { "\($0.name) \($0.address)" },
                "fingerprint": [fingerprint],
                "caName": [ca.certificate.subject.description],
            ]
            return try json(info)
        }

        router.get("/ca.crt") { _, _ in
            Response(
                status: .ok,
                headers: [
                    .contentType: "application/x-x509-ca-cert",
                    .contentDisposition: "attachment; filename=\"shareparty-spike-ca.crt\"",
                ],
                body: .init(byteBuffer: ByteBuffer(bytes: caDER))
            )
        }

        // The page reports each test result; the console is the spike's protocol.
        router.post("/api/report") { request, context -> HTTPResponse.Status in
            let report = try await request.decode(as: Report.self, context: context)
            let mark = report.ok ? "PASS" : "FAIL"
            print("[\(Clock.now)] \(context.clientIP) REPORT \(mark) \(report.test): \(report.detail ?? "")")
            return .noContent
        }

        router.get("/api/state") { _, _ in try json(await store.snapshot()) }

        router.post("/api/text") { request, context -> HTTPResponse.Status in
            let body = try await request.decode(as: TextBody.self, context: context)
            guard !body.text.isEmpty else { throw HTTPError(.badRequest) }
            await store.add(text: body.text, from: context.clientIP)
            print("[\(Clock.now)] \(context.clientIP) TEXT \(body.text.prefix(60).debugDescription)")
            return .created
        }

        // Streamed upload: body chunks go straight to a temporary file, which is moved into the
        // uploads folder only once it is complete.
        router.put("/upload") { request, context -> Response in
            let raw = request.headers[HTTPField.Name("X-Filename")!] ?? "upload"
            let name = sanitize(raw.removingPercentEncoding ?? raw)
            let partial = uploads.appending(path: ".partial-\(UUID().uuidString)")
            FileManager.default.createFile(atPath: partial.path, contents: nil)
            let handle = try FileHandle(forWritingTo: partial)
            let start = Date()
            var size: Int64 = 0
            do {
                for try await buffer in request.body {
                    try handle.write(contentsOf: Data(buffer: buffer, byteTransferStrategy: .noCopy))
                    size += Int64(buffer.readableBytes)
                }
                try handle.close()
            } catch {
                try? handle.close()
                try? FileManager.default.removeItem(at: partial)
                print("[\(Clock.now)] \(context.clientIP) UPLOAD ABORTED \(name) after \(size) bytes: \(error)")
                throw error
            }
            let target = uniqueURL(for: name, in: uploads)
            try FileManager.default.moveItem(at: partial, to: target)
            let seconds = Date().timeIntervalSince(start)
            let upload = Store.Upload(id: UUID(), name: target.lastPathComponent, size: size, seconds: seconds, from: context.clientIP, at: Date())
            await store.add(upload: upload, path: target)
            let mbps = Double(size) / 1_048_576 / max(seconds, 0.001)
            print("[\(Clock.now)] \(context.clientIP) UPLOAD \(target.lastPathComponent) \(size) bytes in \(String(format: "%.1f", seconds)) s (\(String(format: "%.1f", mbps)) MiB/s)")
            return try json(upload, status: .created)
        }

        router.get("/files/{id}") { _, context -> Response in
            guard let id = UUID(uuidString: try context.parameters.require("id")),
                  let (upload, path) = await store.upload(id: id) else { throw HTTPError(.notFound) }
            let body = try await FileIO().loadFile(path: path.path, context: context)
            return Response(status: .ok, headers: [
                .contentType: "application/octet-stream",
                .contentDisposition: contentDisposition(upload.name),
                .contentLength: String(upload.size),
            ], body: body)
        }

        // Generated download of N MiB, for throughput without a file on disk.
        router.get("/test-download") { request, _ -> Response in
            let mib = min(max(request.uri.queryParameters.get("mb", as: Int.self) ?? 100, 1), 8192)
            let chunk = ByteBuffer(repeating: 0x2A, count: 1 << 20)
            return Response(
                status: .ok,
                headers: [
                    .contentType: "application/octet-stream",
                    .contentDisposition: "attachment; filename=\"shareparty-test-\(mib)MiB.bin\"",
                ],
                body: ResponseBody(contentLength: mib << 20) { writer in
                    for _ in 0..<mib { try await writer.write(chunk) }
                    try await writer.finish(nil)
                }
            )
        }

        // Server-Sent Events: "changed" whenever the store changes, a comment as keep-alive.
        router.get("/api/events") { _, context -> Response in
            let client = context.clientIP
            return Response(
                status: .ok,
                headers: [.contentType: "text/event-stream", .cacheControl: "no-store"],
                body: ResponseBody { writer in
                    print("[\(Clock.now)] \(client) SSE open")
                    var seen = -1
                    var ticks = 0
                    do {
                        try await writer.write(ByteBuffer(string: "retry: 2000\n\n"))
                        while !Task.isCancelled {
                            let version = await store.version
                            if version != seen {
                                seen = version
                                try await writer.write(ByteBuffer(string: "event: changed\ndata: \(version)\n\n"))
                            } else if ticks % 15 == 0 {
                                try await writer.write(ByteBuffer(string: ": ping\n\n"))
                            }
                            ticks += 1
                            try await Task.sleep(for: .seconds(1))
                        }
                    } catch {
                        print("[\(Clock.now)] \(client) SSE closed")
                        throw error
                    }
                    try await writer.finish(nil)
                }
            )
        }

        print("""

        shareparty spike
          CA:          \(ca.certificate.subject)
          Fingerprint: \(fingerprint) (SHA-256)
          Files:       \(out.path)
          Interfaces:  \(interfaces.map { "\($0.name) \($0.address)" }.joined(separator: ", "))
          Open:
        \(urls.map { "    \($0)" }.joined(separator: "\n"))

        """)

        // --plain: HTTP on 127.0.0.1 only, to check the page in a browser that does not trust the CA.
        let plain = CommandLine.arguments.contains("--plain")
        if plain { print("  --plain: HTTP on http://127.0.0.1:\(port)/ only, no TLS\n") }
        let app = Application(
            router: router,
            server: plain ? .http1() : try .tls(tlsConfiguration: tls),
            configuration: .init(address: .hostname(plain ? "127.0.0.1" : "0.0.0.0", port: port))
        )
        try await app.runService()
    }

    // MARK: - Helpers

    static func option(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    struct Asset: Sendable {
        let data: Data
        let type: String
    }

    static func loadWeb() throws -> [String: Asset] {
        let types = ["html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8", "css": "text/css; charset=utf-8"]
        var assets: [String: Asset] = [:]
        for file in ["index.html", "app.js", "style.css"] {
            guard let url = Bundle.module.url(forResource: file, withExtension: nil, subdirectory: "Web") else {
                throw HTTPError(.internalServerError, message: "missing resource \(file)")
            }
            assets[file] = Asset(data: try Data(contentsOf: url), type: types[url.pathExtension] ?? "application/octet-stream")
        }
        return assets
    }

    static func json(_ value: some Encodable, status: HTTPResponse.Status = .ok) throws -> Response {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return Response(status: status, headers: [.contentType: "application/json"], body: .init(byteBuffer: ByteBuffer(data: try encoder.encode(value))))
    }

    /// File name from the browser: last path component, no control characters, no leading dots.
    static func sanitize(_ name: String) -> String {
        let last = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        var cleaned = String(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != ":" })
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "upload" : String(cleaned.prefix(200))
    }

    /// `name`, `name (2)`, `name (3)` … before the extension.
    static func uniqueURL(for name: String, in directory: URL) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = directory.appending(path: name)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appending(path: ext.isEmpty ? "\(base) (\(counter))" : "\(base) (\(counter)).\(ext)")
            counter += 1
        }
        return candidate
    }

    /// RFC 6266: an ASCII fallback plus `filename*` in UTF-8 (NFC, APFS may hand out NFD names).
    static func contentDisposition(_ name: String) -> String {
        let name = name.precomposedStringWithCanonicalMapping
        let ascii = String(name.unicodeScalars.map { $0.isASCII && $0 != "\"" && $0 != "\\" ? Character($0) : "_" })
        var attrChar = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        attrChar.insert(charactersIn: "!#$&+-.^_`|~")
        let encoded = name.addingPercentEncoding(withAllowedCharacters: attrChar) ?? ascii
        return "attachment; filename=\"\(ascii)\"; filename*=UTF-8''\(encoded)"
    }
}
