import Foundation
import Hummingbird
import SharepartyCore

// The HTTP API from CONCEPT.md "Endpoints". Scaffold: the read side (static page, activity log) and
// sharing text are wired up; login, upload, download, copy events, withdraw and SSE follow in v0.1.

struct Routes: Sendable {
    let store: Store
    let web: WebProvider

    func register(on router: Router<ServerContext>) {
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

        router.get("/api/shares") { _, _ -> [APILogEntry] in
            try await store.log().map(APILogEntry.init)
        }

        router.post("/api/shares/text") { request, context -> EditedResponse<APILogEntry> in
            let body = try await request.decode(as: TextShareRequest.self, context: context)
            let text = body.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw HTTPError(.badRequest) }
            let share = try await store.shareText(text)
            let entry = try await store.log().first { $0.share.id == share.id }
                ?? LogEntry(share: share, events: [])
            return .init(status: .created, response: APILogEntry(entry))
        }
    }
}

// MARK: - DTOs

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
