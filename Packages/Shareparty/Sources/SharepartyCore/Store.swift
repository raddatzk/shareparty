import Foundation
import GRDB

/// The store: SQLite via GRDB, wrapped in an actor so the app, the server and the share extension
/// all go through the same serialized service layer (CONCEPT.md "Architecture"). Schema changes are
/// migrations; the UI observes changes (to be wired up with ValueObservation).
public actor Store {
    private let dbQueue: DatabaseQueue
    /// The Mac itself, created once and reused as the origin device of shares made on the Mac.
    public nonisolated let macDeviceId: UUID

    /// Opens (or creates) the database at `url`. Pass `nil` for an in-memory store (tests).
    public init(url: URL?, macDeviceName: String) throws {
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            dbQueue = try DatabaseQueue(path: url.path)
        } else {
            dbQueue = try DatabaseQueue()
        }
        try Self.migrator.migrate(dbQueue)
        macDeviceId = try dbQueue.write { db in
            try Self.ensureMac(db, name: macDeviceName)
        }
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "device") { t in
                t.primaryKey("id", .blob)
                t.column("name", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("firstSeen", .datetime).notNull()
                t.column("lastSeen", .datetime).notNull()
            }
            try db.create(table: "share") { t in
                t.primaryKey("id", .blob)
                t.column("kind", .text).notNull()
                t.column("title", .text)
                t.column("text", .text)
                t.column("bookmark", .blob)
                t.column("storedPath", .text)
                t.column("size", .integer)
                t.column("contentType", .text)
                t.column("originDeviceId", .blob).notNull().references("device")
                t.column("createdAt", .datetime).notNull()
                t.column("revokedAt", .datetime)
            }
            try db.create(table: "event") { t in
                t.primaryKey("id", .blob)
                t.column("shareId", .blob).notNull().references("share", onDelete: .cascade)
                t.column("action", .text).notNull()
                t.column("deviceId", .blob).references("device")
                t.column("ip", .text)
                t.column("userAgent", .text)
                t.column("at", .datetime).notNull()
            }
            try db.create(index: "event_shareId", on: "event", columns: ["shareId"])
            // session (CONCEPT.md): only the hash of the token is stored, never the token itself.
            try db.create(table: "session") { t in
                t.primaryKey("tokenHash", .blob)
                t.column("deviceId", .blob).notNull().references("device")
                t.column("createdAt", .datetime).notNull()
                t.column("expiresAt", .datetime).notNull()
                t.column("lastUsedAt", .datetime).notNull()
            }
        }
        return migrator
    }

    private static func ensureMac(_ db: Database, name: String) throws -> UUID {
        if let mac = try Device.filter(Column("kind") == DeviceKind.mac.rawValue).fetchOne(db) {
            if mac.name != name {
                try db.execute(sql: "UPDATE device SET name = ? WHERE id = ?", arguments: [name, mac.id])
            }
            return mac.id
        }
        var mac = Device(name: name, kind: .mac)
        try mac.insert(db)
        return mac.id
    }

    // MARK: - Writes

    @discardableResult
    public func shareText(_ text: String, from deviceId: UUID? = nil) throws -> Share {
        try dbQueue.write { db in
            var share = Share(kind: .text, text: text, originDeviceId: deviceId ?? self.macDeviceId)
            try share.insert(db)
            var event = Event(shareId: share.id, action: .shared, deviceId: share.originDeviceId)
            try event.insert(db)
            return share
        }
    }

    @discardableResult
    public func record(_ event: Event) throws -> Event {
        try dbQueue.write { db in
            var event = event
            try event.insert(db)
            return event
        }
    }

    /// Withdraws a share: marks it revoked and appends a `revoked` event. Returns the stored path of
    /// an upload when `purge` is set, so the caller can delete the file and then record `.purged`.
    @discardableResult
    public func revoke(_ shareId: UUID, by deviceId: UUID? = nil) throws -> Share? {
        try dbQueue.write { db in
            guard var share = try Share.fetchOne(db, key: shareId) else { return nil }
            if share.revokedAt == nil {
                share.revokedAt = Date()
                try share.update(db)
                var event = Event(shareId: shareId, action: .revoked, deviceId: deviceId)
                try event.insert(db)
            }
            return share
        }
    }

    // MARK: - Reads

    /// The activity log: every share with its events, newest share first.
    public func log() throws -> [LogEntry] {
        try dbQueue.read { db in
            let shares = try Share.order(Column("createdAt").desc).fetchAll(db)
            return try shares.map { share in
                let events = try Event.filter(Column("shareId") == share.id)
                    .order(Column("at")).fetchAll(db)
                return LogEntry(share: share, events: events)
            }
        }
    }

    public func share(_ id: UUID) throws -> Share? {
        try dbQueue.read { db in try Share.fetchOne(db, key: id) }
    }
}
