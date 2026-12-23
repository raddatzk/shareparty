import Crypto
import Foundation
import Hummingbird
import NIOCore
import SharepartyCore

// The HTTP API from CONCEPT.md "Endpoints". Public: the static page, /healthz, /api/me, /api/login,
// /api/logout. Everything else requires a valid session. Upload, download, copy events, delete and
// SSE follow in the rest of v0.1.
struct Routes: Sendable {
    let store: Store
    let web: WebProvider
    let credentials: Credentials
    let uploads: Uploads
    let rateLimiter: LoginRateLimiter
    /// The content-encryption layer, or nil when off. When present, payloads (text and file bytes)
    /// travel as ciphertext and the browser carries the matching key.
    var encryption: ContentEncryption? = nil

    func register(on router: Router<ServerContext>) {
        registerPublic(on: router)
        registerAuth(on: router)
        registerProtected(on: router)
    }

    /// A log entry for the wire: when encryption is on, a text share's content travels as ciphertext
    /// (base64 of a sealed frame) so the proxy never sees it; the browser decrypts it for display.
    /// File names and sizes are metadata and stay in the clear.
    private func apiEntry(_ entry: LogEntry) -> APILogEntry {
        var dto = APILogEntry(entry)
        if let encryption, let text = entry.share.text {
            dto.text = ContentCrypto.seal(Data(text.utf8), key: encryption.key).base64EncodedString()
        }
        return dto
    }

    /// Reads a text payload posted by the browser: plaintext when encryption is off, else base64 of a
    /// sealed frame to open with the content key. A blob that isn't valid base64 or won't open is a 400.
    private func openPostedText(_ raw: String) throws -> String {
        guard let encryption else { return raw }
        guard let blob = Data(base64Encoded: raw),
              let opened = try? ContentCrypto.open(blob, key: encryption.key) else {
            throw HTTPError(.badRequest, message: "could not decrypt the text")
        }
        return String(decoding: opened, as: UTF8.self)
    }

    private func registerPublic(on router: Router<ServerContext>) {
        router.get("/healthz") { _, _ in "ok" }

        for (path, file) in [("/", "index.html"), ("/i18n.js", "i18n.js"), ("/app.js", "app.js"), ("/style.css", "style.css"),
                             ("/crypto.js", "crypto.js")] {
            router.get(RouterPath(path)) { _, _ -> Response in
                guard let asset = web.asset(file) else { throw HTTPError(.notFound) }
                return Response(
                    status: .ok,
                    // The assets are embedded in the app bundle and change with an app update, with no
                    // versioned URLs; `no-store` keeps the browser from serving a stale page or script
                    // after an update (without it a reload may keep the old app.js).
                    headers: [.contentType: asset.contentType, .cacheControl: "no-store"],
                    body: .init(byteBuffer: ByteBuffer(bytes: asset.data))
                )
            }
        }

        // The download service worker (CONCEPT.md "Content encryption"). Served at the root with
        // `Service-Worker-Allowed: /` so a script at `/sw.js` may control the whole origin, and
        // `no-store` so a new app version's worker is picked up.
        router.get("/sw.js") { _, _ -> Response in
            guard let asset = web.asset("sw.js") else { throw HTTPError(.notFound) }
            var headers: HTTPFields = [.contentType: asset.contentType, .cacheControl: "no-store"]
            headers[.serviceWorkerAllowed] = "/"
            return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(bytes: asset.data)))
        }

        // The page asks this to decide: set up on the Mac, log in, or show the app — and whether
        // content encryption is on, so it knows to encrypt/decrypt payloads.
        router.get("/api/me") { _, context -> MeResponse in
            MeResponse(authenticated: context.authDeviceId != nil,
                       needsSetup: !(try credentials.hasPassword()),
                       encryption: encryption != nil)
        }
    }

    private func registerAuth(on router: Router<ServerContext>) {
        router.post("/api/login") { request, context -> EditedResponse<MeResponse> in
            let ip = context.clientIP
            if let wait = await rateLimiter.retryAfter(ip) {
                throw HTTPError(.tooManyRequests, message: "try again in \(wait) s")
            }
            let body = try await request.decode(as: LoginRequest.self, context: context)
            guard try credentials.verify(body.password) else {
                await rateLimiter.recordFailure(ip)
                throw HTTPError(.unauthorized, message: "wrong password")
            }
            await rateLimiter.recordSuccess(ip)
            let name = body.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            let session = try await store.createSession(deviceName: name.isEmpty ? "browser" : name)
            var response = EditedResponse(response: MeResponse(
                authenticated: true, needsSetup: false, encryption: encryption != nil))
            response.setCookie(SessionCookie.set(session.value))
            return response
        }

        router.post("/api/logout") { request, _ -> EditedResponse<MeResponse> in
            if let token = request.cookies[SessionCookie.name]?.value, !token.isEmpty {
                try await store.deleteSession(token)
            }
            var response = EditedResponse(response: MeResponse(
                authenticated: false, needsSetup: !(try credentials.hasPassword()),
                encryption: encryption != nil))
            response.setCookie(SessionCookie.clear())
            return response
        }
    }

    private func registerProtected(on router: Router<ServerContext>) {
        let protected = router.group("").add(middleware: RequireAuthMiddleware())

        protected.get("/api/shares") { _, _ -> [APILogEntry] in
            try await store.log().map(apiEntry)
        }

        // The password-wrapped content key (CONCEPT.md "Content encryption"): the browser fetches it
        // after login and unwraps it locally with the password, so the proxy only sees the wrapped
        // blob. 404 when encryption is off.
        protected.get("/api/content-key") { _, _ -> Response in
            guard let encryption else { throw HTTPError(.notFound) }
            return Response(
                status: .ok,
                headers: [.contentType: "application/octet-stream", .cacheControl: "no-store"],
                body: .init(byteBuffer: ByteBuffer(bytes: encryption.wrappedKey)))
        }

        // Live updates over Server-Sent Events (CONCEPT.md "Activity log with live updates (SSE)").
        // Each store change becomes a `changed` event; the browser re-fetches /api/shares. The body
        // keeps streaming until the client disconnects (the write then fails and the loop ends).
        protected.get("/api/events") { _, _ -> Response in
            let changes = await store.changes()
            let body = ResponseBody { writer in
                // An initial event so a just-connected client loads at once, plus a reconnect hint.
                try await writer.write(ByteBuffer(string: "retry: 3000\n\nevent: changed\ndata: 1\n\n"))
                for await _ in changes {
                    try await writer.write(ByteBuffer(string: "event: changed\ndata: 1\n\n"))
                }
                try await writer.finish(nil)
            }
            return Response(
                status: .ok,
                headers: [.contentType: "text/event-stream", .cacheControl: "no-store"],
                body: body)
        }

        protected.post("/api/shares/text") { request, context -> EditedResponse<APILogEntry> in
            let body = try await request.decode(as: TextShareRequest.self, context: context)
            let text = try openPostedText(body.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw HTTPError(.badRequest) }
            let share = try await store.shareText(text, from: context.authDeviceId)
            let entry = try await store.logEntry(share.id) ?? LogEntry(share: share, events: [])
            return .init(status: .created, response: apiEntry(entry))
        }

        // Upload a file into the inbox, streamed to disk (CONCEPT.md "Upload … into the inbox folder").
        // The file name comes in `X-Filename` (percent-encoded); the body is the raw bytes.
        protected.post("/api/shares/upload") { request, context -> EditedResponse<APILogEntry> in
            let rawName = request.headers[.xFilename]?.removingPercentEncoding ?? "upload"
            let name = uploads.sanitizedName(rawName)
            let contentType = request.headers[.contentType] ?? "application/octet-stream"
            let id = UUID()
            let fileURL = try uploads.makeFile(shareID: id, name: name)

            // With encryption on the body is a sealed stream: decrypt each frame before writing, and
            // cap / record the *plaintext* size. The decoder caps a chunk at the frame size, so a
            // crafted length can't force a huge allocation; a bad frame or a truncated stream is a 400.
            let decoder = encryption.map { ContentCrypto.FrameDecoder(key: $0.key) }
            var total = 0
            do {
                let handle = try FileHandle(forWritingTo: fileURL)
                defer { try? handle.close() }
                for try await chunk in request.body {
                    let plaintexts: [Data]
                    if let decoder {
                        do { plaintexts = try decoder.feed(Data(chunk.readableBytesView)) }
                        catch { throw HTTPError(.badRequest, message: "could not decrypt the upload") }
                    } else {
                        plaintexts = [Data(chunk.readableBytesView)]
                    }
                    for plaintext in plaintexts {
                        total += plaintext.count
                        if total > uploads.maxBytes {
                            throw HTTPError(.contentTooLarge, message: "upload exceeds the size limit")
                        }
                        try handle.write(contentsOf: plaintext)
                    }
                }
                if let decoder {
                    do { try decoder.finish() }
                    catch { throw HTTPError(.badRequest, message: "the encrypted upload was incomplete") }
                }
            } catch let error as HTTPError {
                uploads.removeFile(shareID: id)
                throw error
            } catch {
                uploads.removeFile(shareID: id)
                throw HTTPError(.internalServerError, message: "could not store the upload")
            }

            let share = try await store.recordUpload(
                id: id, filename: name, size: Int64(total),
                contentType: contentType, storedPath: fileURL.path, from: context.authDeviceId)
            let entry = try await store.logEntry(share.id) ?? LogEntry(share: share, events: [])
            return .init(status: .created, response: apiEntry(entry))
        }

        // Download an uploaded file (CONCEPT.md "Download in the browser"). The file is served only
        // through the share id, never a path, always as an attachment so it can't run in the browser.
        // Supports HTTP byte ranges for resuming (Accept-Ranges, Range → 206/Content-Range, 416),
        // If-Range, and conditional GET via ETag/Last-Modified. A withdrawn upload is 410 Gone.
        protected.get("/api/shares/:id/download") { request, context -> Response in
            let id = try Self.shareID(context)
            guard let share = try await store.share(id), share.kind != .text else {
                throw HTTPError(.notFound)
            }
            if share.revokedAt != nil { throw HTTPError(.gone) }
            guard let path = Self.filePath(for: share), FileManager.default.fileExists(atPath: path) else {
                throw HTTPError(.notFound)
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            let mtime = (attrs?[.modificationDate] as? Date) ?? Date()
            let etag = "\"\(size)-\(Int(mtime.timeIntervalSince1970))\""

            var headers: HTTPFields = [
                .contentType: share.contentType ?? "application/octet-stream",
                .contentDisposition: Self.attachment(share.title ?? "download"),
                .acceptRanges: "bytes",
                .eTag: etag,
                .lastModified: Self.httpDate(mtime),
                .cacheControl: "private, no-cache",
            ]

            // Encrypted download: the browser decrypts before saving, so range/resume and conditional
            // GET don't apply — the whole file is sealed into a stream (Content-Length is the framed
            // size) and the Service Worker reassembles it. See CONCEPT.md "Content encryption".
            if let encryption {
                _ = try? await store.record(Event(shareId: id, action: .downloaded,
                                                  deviceId: context.authDeviceId, ip: context.clientIP))
                var encHeaders: HTTPFields = [
                    .contentType: "application/octet-stream",
                    .contentDisposition: Self.attachment(share.title ?? "download"),
                    .cacheControl: "private, no-store",
                    .acceptRanges: "none",
                ]
                encHeaders[.xEncrypted] = "1"
                encHeaders[.contentLength] = String(ContentCrypto.framedByteCount(plaintextByteCount: size))
                return Response(status: .ok, headers: encHeaders,
                                body: Self.encryptedFileBody(path: path, size: size, key: encryption.key))
            }

            // Conditional GET: an unchanged resource needs no body.
            if let match = request.headers[.ifNoneMatch], match == etag || match == "*" {
                return Response(status: .notModified, headers: headers)
            }

            // Honour Range unless If-Range says the resource has since changed.
            var rangeHeader = request.headers[.range]
            if let ifRange = request.headers[.ifRange], ifRange != etag { rangeHeader = nil }

            _ = try? await store.record(Event(shareId: id, action: .downloaded,
                                              deviceId: context.authDeviceId, ip: context.clientIP))

            if let rangeHeader, case let parsed = Self.parseRange(rangeHeader, size: size) {
                switch parsed {
                case .unsatisfiable:
                    headers[.contentRange] = "bytes */\(size)"
                    return Response(status: .rangeNotSatisfiable, headers: headers)
                case .satisfiable(let start, let end):
                    headers[.contentRange] = "bytes \(start)-\(end)/\(size)"
                    headers[.contentLength] = String(end - start + 1)
                    return Response(status: .partialContent, headers: headers,
                                    body: Self.fileBody(path: path, offset: start, count: end - start + 1))
                case .ignore:
                    break // fall through to the full response
                }
            }

            headers[.contentLength] = String(size)
            return Response(status: .ok, headers: headers,
                            body: Self.fileBody(path: path, offset: 0, count: size))
        }

        // Delete a share (CONCEPT.md "Activity log … Delete"): removes it and its events from the log
        // entirely, and for an upload the stored file too. A file reference only drops the share; the
        // original file on the Mac is never touched.
        protected.delete("/api/shares/:id") { _, context -> Response in
            let id = try Self.shareID(context)
            guard let share = try await store.delete(id) else { throw HTTPError(.notFound) }
            if share.kind == .upload, let path = share.storedPath {
                Uploads.removeStoredFile(at: path)
            }
            return Response(status: .noContent)
        }

        // Records that a device copied a text share (a "pickup" in the activity log).
        protected.post("/api/shares/:id/copied") { request, context -> Response in
            let id = try Self.shareID(context)
            guard try await store.share(id) != nil else { throw HTTPError(.notFound) }
            _ = try await store.record(Event(
                shareId: id, action: .copied, deviceId: context.authDeviceId,
                ip: context.clientIP, userAgent: request.headers[.userAgent]))
            return Response(status: .noContent)
        }
    }

    /// The on-disk path a downloadable share serves from: the stored copy for an `.upload`, or the
    /// bookmark resolved back to the original file for a `.fileRef`. `.text` has none. A stale bookmark
    /// (the file moved or was deleted) resolves to a path that no longer exists — the caller's
    /// `fileExists` check then turns it into a 404. The app is not sandboxed, so resolving a plain
    /// bookmark needs no security-scoped access.
    static func filePath(for share: Share) -> String? {
        switch share.kind {
        case .upload:
            return share.storedPath
        case .fileRef:
            guard let data = share.bookmark else { return nil }
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [],
                                     relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
            return url.path
        case .text:
            return nil
        }
    }

    /// Parses the `:id` path parameter as a share UUID.
    private static func shareID(_ context: ServerContext) throws -> UUID {
        guard let raw = context.parameters.get("id"), let id = UUID(uuidString: raw) else {
            throw HTTPError(.badRequest, message: "invalid share id")
        }
        return id
    }

    /// A `Content-Disposition: attachment` value with both an ASCII fallback name and an RFC 5987
    /// UTF-8 name, so non-ASCII file names survive.
    private static func attachment(_ name: String) -> String {
        let ascii = String(name.unicodeScalars.map { scalar -> Character in
            (scalar.isASCII && scalar != "\"" && scalar != "\\" && scalar.value >= 0x20) ? Character(scalar) : "_"
        })
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ascii
        return "attachment; filename=\"\(ascii)\"; filename*=UTF-8''\(encoded)"
    }

    /// Streams the file at `path` as a sealed frame stream of exactly `framedByteCount(size)` bytes:
    /// the header, then one 1 MiB-plaintext frame per chunk, the last one flagged. The reader side is
    /// `ContentCrypto.FrameDecoder`. Reads the file in `chunkSize` steps so the Mac never holds the
    /// whole file in memory.
    private static func encryptedFileBody(path: String, size: Int, key: SymmetricKey) -> ResponseBody {
        let framed = ContentCrypto.framedByteCount(plaintextByteCount: size)
        return ResponseBody(contentLength: framed) { writer in
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            let messageID = ContentCrypto.newMessageID()
            try await writer.write(ByteBuffer(bytes: ContentCrypto.streamHeader(messageID: messageID)))
            let chunks = ContentCrypto.chunkCount(plaintextByteCount: size)
            var sent = 0
            for index in 0..<chunks {
                let want = min(ContentCrypto.chunkSize, size - sent)
                let plaintext = (try handle.read(upToCount: want)) ?? Data()
                let frame = ContentCrypto.framedChunk(plaintext, key: key, messageID: messageID,
                                                      index: index, isLast: index == chunks - 1)
                try await writer.write(ByteBuffer(bytes: frame))
                sent += plaintext.count
            }
            try await writer.finish(nil)
        }
    }

    /// Streams `count` bytes of the file at `path`, starting at `offset`, in 64 KiB chunks.
    private static func fileBody(path: String, offset: Int, count: Int) -> ResponseBody {
        ResponseBody(contentLength: count) { writer in
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            if offset > 0 { try handle.seek(toOffset: UInt64(offset)) }
            var remaining = count
            while remaining > 0, let chunk = try handle.read(upToCount: min(64 * 1024, remaining)),
                  !chunk.isEmpty {
                try await writer.write(ByteBuffer(bytes: chunk))
                remaining -= chunk.count
            }
            try await writer.finish(nil)
        }
    }

    enum ParsedRange: Equatable {
        case ignore                       // malformed or multi-range: serve the whole file
        case unsatisfiable                // syntactically valid but outside the file: 416
        case satisfiable(start: Int, end: Int)
    }

    /// Parses a single HTTP byte-range header (`bytes=…`) against a known file size. Only a single
    /// range is supported; a multi-range or malformed header is ignored (full response).
    static func parseRange(_ header: String, size: Int) -> ParsedRange {
        guard header.hasPrefix("bytes=") else { return .ignore }
        let spec = header.dropFirst("bytes=".count)
        guard !spec.contains(",") else { return .ignore }
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return .ignore }
        let startStr = parts[0].trimmingCharacters(in: .whitespaces)
        let endStr = parts[1].trimmingCharacters(in: .whitespaces)

        if startStr.isEmpty {
            // Suffix range: the last N bytes.
            guard let suffix = Int(endStr), suffix > 0 else { return .ignore }
            guard size > 0 else { return .unsatisfiable }
            let length = min(suffix, size)
            return .satisfiable(start: size - length, end: size - 1)
        }
        guard let start = Int(startStr) else { return .ignore }
        if start >= size { return .unsatisfiable }
        let end: Int
        if endStr.isEmpty {
            end = size - 1
        } else {
            guard let parsedEnd = Int(endStr) else { return .ignore }
            if parsedEnd < start { return .unsatisfiable }
            end = min(parsedEnd, size - 1)
        }
        return .satisfiable(start: start, end: end)
    }

    /// An RFC 1123 HTTP date (always GMT), for `Last-Modified`.
    private static func httpDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: date)
    }
}

// MARK: - DTOs

struct LoginRequest: Decodable {
    let password: String
    let deviceName: String
}

struct MeResponse: ResponseCodable {
    let authenticated: Bool
    let needsSetup: Bool
    let encryption: Bool

    init(authenticated: Bool, needsSetup: Bool, encryption: Bool = false) {
        self.authenticated = authenticated
        self.needsSetup = needsSetup
        self.encryption = encryption
    }
}

struct TextShareRequest: Decodable {
    let text: String
}

struct APIEvent: ResponseCodable {
    let action: String
    let deviceId: String?
    let ip: String?
    let at: Date

    init(_ event: Event) {
        action = event.action.rawValue
        deviceId = event.deviceId?.uuidString
        ip = event.ip
        at = event.at
    }
}

struct APILogEntry: ResponseCodable {
    let id: String
    let kind: String
    let title: String?
    var text: String?
    let size: Int64?
    let contentType: String?
    let createdAt: Date
    let revokedAt: Date?
    let events: [APIEvent]

    init(_ entry: LogEntry) {
        id = entry.share.id.uuidString
        kind = entry.share.kind.rawValue
        title = entry.share.title
        text = entry.share.text
        size = entry.share.size
        contentType = entry.share.contentType
        createdAt = entry.share.createdAt
        revokedAt = entry.share.revokedAt
        events = entry.events.map(APIEvent.init)
    }
}
