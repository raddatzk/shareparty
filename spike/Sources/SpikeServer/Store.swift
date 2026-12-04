import Foundation

/// In-memory state of the spike: shared texts and received uploads. A version counter lets the
/// SSE stream tell the page that something changed.
actor Store {
    struct Text: Codable, Sendable {
        let id: UUID
        let text: String
        let from: String
        let at: Date
    }

    struct Upload: Codable, Sendable {
        let id: UUID
        let name: String
        let size: Int64
        let seconds: Double
        let from: String
        let at: Date
    }

    struct Snapshot: Codable, Sendable {
        let texts: [Text]
        let uploads: [Upload]
    }

    private(set) var version = 0
    private var texts: [Text] = []
    private var uploads: [Upload] = []
    private var uploadPaths: [UUID: URL] = [:]

    func add(text: String, from: String) {
        texts.insert(Text(id: UUID(), text: text, from: from, at: Date()), at: 0)
        version += 1
    }

    func add(upload: Upload, path: URL) {
        uploads.insert(upload, at: 0)
        uploadPaths[upload.id] = path
        version += 1
    }

    func upload(id: UUID) -> (Upload, URL)? {
        guard let upload = uploads.first(where: { $0.id == id }), let path = uploadPaths[id] else { return nil }
        return (upload, path)
    }

    func snapshot() -> Snapshot {
        Snapshot(texts: texts, uploads: uploads)
    }
}
