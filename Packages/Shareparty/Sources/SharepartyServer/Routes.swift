import Foundation
import Hummingbird
import NIOCore
import SharepartyCore

// The HTTP API from CONCEPT.md "Endpoints". Public: the static page, /healthz, /api/me, /api/login,
// /api/logout. Everything else requires a valid session. Upload, download, copy events, withdraw and
// SSE follow in the rest of v0.1.
struct Routes: Sendable {
    let store: Store
    let web: WebProvider
    let credentials: Credentials
    let uploads: Uploads
    let rateLimiter: LoginRateLimiter

    func register(on router: Router<ServerContext>) {
        registerPublic(on: router)
        registerAuth(on: router)
        registerProtected(on: router)
    }

    private func registerPublic(on router: Router<ServerContext>) {
        router.get("/healthz") { _, _ in "ok" }

        for (path, file) in [("/", "index.html"), ("/app.js", "app.js"), ("/style.css", "style.css")] {
            router.get(RouterPath(path)) { _, _ -> Response in
                guard let asset = web.asset(file) else { throw HTTPError(.notFound) }
                return Response(
                    status: .ok,
                    headers: [.contentType: asset.contentType],
                    body: .init(byteBuffer: ByteBuffer(bytes: asset.data))
                )
            }
        }

        // The page asks this to decide: set up on the Mac, log in, or show the app.
        router.get("/api/me") { _, context -> MeResponse in
            MeResponse(authenticated: context.authDeviceId != nil,
                       needsSetup: !(try credentials.hasPassword()))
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
            var response = EditedResponse(response: MeResponse(authenticated: true, needsSetup: false))
            response.setCookie(SessionCookie.set(session.value))
            return response
        }

        router.post("/api/logout") { request, _ -> EditedResponse<MeResponse> in
            if let token = request.cookies[SessionCookie.name]?.value, !token.isEmpty {
                try await store.deleteSession(token)
            }
            var response = EditedResponse(response: MeResponse(
                authenticated: false, needsSetup: !(try credentials.hasPassword())))
            response.setCookie(SessionCookie.clear())
            return response
        }
    }

    private func registerProtected(on router: Router<ServerContext>) {
        let protected = router.group("").add(middleware: RequireAuthMiddleware())

        protected.get("/api/shares") { _, _ -> [APILogEntry] in
            try await store.log().map(APILogEntry.init)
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
            let text = body.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw HTTPError(.badRequest) }
            let share = try await store.shareText(text, from: context.authDeviceId)
            let entry = try await store.logEntry(share.id) ?? LogEntry(share: share, events: [])
            return .init(status: .created, response: APILogEntry(entry))
        }

        // Upload a file into the inbox, streamed to disk (CONCEPT.md "Upload … into the inbox folder").
        // The file name comes in `X-Filename` (percent-encoded); the body is the raw bytes.
        protected.post("/api/shares/upload") { request, context -> EditedResponse<APILogEntry> in
            let rawName = request.headers[.xFilename]?.removingPercentEncoding ?? "upload"
            let name = uploads.sanitizedName(rawName)
            let contentType = request.headers[.contentType] ?? "application/octet-stream"
            let id = UUID()
            let fileURL = try uploads.makeFile(shareID: id, name: name)

            var total = 0
            do {
                let handle = try FileHandle(forWritingTo: fileURL)
                defer { try? handle.close() }
                for try await chunk in request.body {
                    total += chunk.readableBytes
                    if total > uploads.maxBytes {
                        uploads.removeFile(shareID: id)
                        throw HTTPError(.contentTooLarge, message: "upload exceeds the size limit")
                    }
                    try handle.write(contentsOf: Data(chunk.readableBytesView))
                }
            } catch let error as HTTPError {
                throw error
            } catch {
                uploads.removeFile(shareID: id)
                throw HTTPError(.internalServerError, message: "could not store the upload")
            }

            let share = try await store.recordUpload(
                id: id, filename: name, size: Int64(total),
                contentType: contentType, storedPath: fileURL.path, from: context.authDeviceId)
            let entry = try await store.logEntry(share.id) ?? LogEntry(share: share, events: [])
            return .init(status: .created, response: APILogEntry(entry))
        }

        // Download an uploaded file (CONCEPT.md "Download in the browser"). The file is served only
        // through the share id, never a path, always as an attachment so it can't run in the browser.
        // This is the simple, whole-file download; byte ranges / resuming are v0.2.
        protected.get("/api/shares/:id/download") { _, context -> Response in
            let id = try Self.shareID(context)
            guard let share = try await store.share(id), share.kind == .upload,
                  share.revokedAt == nil, let path = share.storedPath,
                  FileManager.default.fileExists(atPath: path) else {
                throw HTTPError(.notFound)
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue
            _ = try? await store.record(Event(shareId: id, action: .downloaded,
                                              deviceId: context.authDeviceId, ip: context.clientIP))

            let body = ResponseBody(contentLength: size) { writer in
                let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
                defer { try? handle.close() }
                while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                    try await writer.write(ByteBuffer(bytes: chunk))
                }
                try await writer.finish(nil)
            }
            return Response(
                status: .ok,
                headers: [.contentType: share.contentType ?? "application/octet-stream",
                          .contentDisposition: Self.attachment(share.title ?? "download")],
                body: body)
        }

        // Withdraw a share (CONCEPT.md "Activity log … withdraw"): marks it revoked and logs the event.
        // For an upload, the stored file is deleted too and a `purged` event is logged.
        protected.post("/api/shares/:id/withdraw") { _, context -> APILogEntry in
            let id = try Self.shareID(context)
            guard let share = try await store.revoke(id, by: context.authDeviceId) else {
                throw HTTPError(.notFound)
            }
            if share.kind == .upload,
               let path = share.storedPath, FileManager.default.fileExists(atPath: path) {
                uploads.removeFile(shareID: id)
                _ = try? await store.record(Event(shareId: id, action: .purged, deviceId: context.authDeviceId))
            }
            guard let entry = try await store.logEntry(id) else { throw HTTPError(.notFound) }
            return APILogEntry(entry)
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
}

// MARK: - DTOs

struct LoginRequest: Decodable {
    let password: String
    let deviceName: String
}

struct MeResponse: ResponseCodable {
    let authenticated: Bool
    let needsSetup: Bool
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
    let text: String?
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
