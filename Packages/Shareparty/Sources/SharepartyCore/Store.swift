import Crypto
import Foundation
import GRDB

/// A freshly minted session: the raw token goes into the cookie once, only its hash is stored.
public struct SessionToken: Sendable {
    public let value: String
    public let deviceId: UUID
}

/// The store: SQLite via GRDB, wrapped in an actor so the app, the server and the share extension
/// all go through the same serialized service layer (CONCEPT.md "Architecture"). Schema changes are
/// migrations; the UI observes changes (to be wired up with ValueObservation).
public actor Store {
    private let dbQueue: DatabaseQueue
    /// The Mac itself, created once and reused as the origin device of shares made on the Mac.
    public nonisolated let macDeviceId: UUID
    /// Subscribers to activity-log changes, used by the SSE endpoint for live updates.
    private var changeSubscribers: [UUID: AsyncStream<Void>.Continuation] = [:]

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

    // MARK: - Change notifications (for SSE live updates)

    /// Yields once whenever the activity log changes (a new share or upload, a copy, a withdraw).
    /// The SSE endpoint turns each yield into a "changed" event the browser reacts to.
    public func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        changeSubscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        return stream
    }

    private func unsubscribe(_ id: UUID) { changeSubscribers[id] = nil }

    private func notifyChange() {
        for continuation in changeSubscribers.values { continuation.yield(()) }
    }

    // MARK: - Writes

    @discardableResult
    public func shareText(_ text: String, from deviceId: UUID? = nil) throws -> Share {
        let share = try dbQueue.write { db -> Share in
            var share = Share(kind: .text, text: text, originDeviceId: deviceId ?? self.macDeviceId)
            try share.insert(db)
            var event = Event(shareId: share.id, action: .shared, deviceId: share.originDeviceId)
            try event.insert(db)
            return share
        }
        notifyChange()
        return share
    }

    /// Records a file uploaded from another device: a `.upload` share pointing at the stored file,
    /// plus a `shared` event (CONCEPT.md "Upload from the browser into the inbox folder").
    @discardableResult
    public func recordUpload(id: UUID = UUID(), filename: String, size: Int64, contentType: String?,
                             storedPath: String, from deviceId: UUID? = nil) throws -> Share {
        let share = try dbQueue.write { db -> Share in
            var share = Share(id: id, kind: .upload, title: filename, storedPath: storedPath,
                              size: size, contentType: contentType,
                              originDeviceId: deviceId ?? self.macDeviceId)
            try share.insert(db)
            var event = Event(shareId: share.id, action: .shared, deviceId: deviceId)
            try event.insert(db)
            return share
        }
        notifyChange()
        return share
    }

    /// Records a file offered from the Mac by reference (CONCEPT.md "Dropping onto the menu bar icon
    /// creates a file reference"): a `.fileRef` share holding a bookmark to the original file — no copy
    /// is made — plus a `shared` event. The bookmark is resolved to a path only when the file is
    /// downloaded; withdrawing a `.fileRef` never touches the original file.
    @discardableResult
    public func shareFile(bookmark: Data, title: String, size: Int64?, contentType: String?,
                          from deviceId: UUID? = nil) throws -> Share {
        let share = try dbQueue.write { db -> Share in
            var share = Share(kind: .fileRef, title: title, bookmark: bookmark, size: size,
                              contentType: contentType, originDeviceId: deviceId ?? self.macDeviceId)
            try share.insert(db)
            var event = Event(shareId: share.id, action: .shared, deviceId: share.originDeviceId)
            try event.insert(db)
            return share
        }
        notifyChange()
        return share
    }

    @discardableResult
    public func record(_ event: Event) throws -> Event {
        let stored = try dbQueue.write { db -> Event in
            var event = event
            try event.insert(db)
            return event
        }
        notifyChange()
        return stored
    }

    /// Withdraws a share: marks it revoked and appends a `revoked` event. Returns the stored path of
    /// an upload when `purge` is set, so the caller can delete the file and then record `.purged`.
    @discardableResult
    public func revoke(_ shareId: UUID, by deviceId: UUID? = nil) throws -> Share? {
        let share = try dbQueue.write { db -> Share? in
            guard var share = try Share.fetchOne(db, key: shareId) else { return nil }
            if share.revokedAt == nil {
                share.revokedAt = Date()
                try share.update(db)
                var event = Event(shareId: shareId, action: .revoked, deviceId: deviceId)
                try event.insert(db)
            }
            return share
        }
        if share != nil { notifyChange() }
        return share
    }

    /// Hard-deletes a share and, via the cascade on `event.shareId`, all its events — leaving no trace
    /// in the log. Returns the removed share (so the caller can purge its stored file), or nil if it
    /// was already gone. Unlike `revoke`, this keeps no audit record; it backs the Mac owner's "Delete"
    /// in the popover (a deliberate deviation from the always-logged principle, see CONCEPT.md).
    @discardableResult
    public func delete(_ shareId: UUID) throws -> Share? {
        let share = try dbQueue.write { db -> Share? in
            guard let share = try Share.fetchOne(db, key: shareId) else { return nil }
            try share.delete(db)
            return share
        }
        if share != nil { notifyChange() }
        return share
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

    /// One share with its events, newest events last. Nil when the share does not exist.
    public func logEntry(_ id: UUID) throws -> LogEntry? {
        try dbQueue.read { db in
            guard let share = try Share.fetchOne(db, key: id) else { return nil }
            let events = try Event.filter(Column("shareId") == id).order(Column("at")).fetchAll(db)
            return LogEntry(share: share, events: events)
        }
    }

    // MARK: - Sessions (CONCEPT.md "Login and session")

    /// Creates a session for the device with this name (a browser), returning the raw token. Only
    /// the token's SHA-256 is stored; the raw value is shown once, in the cookie.
    public func createSession(deviceName: String, ttl: TimeInterval = 30 * 86400) throws -> SessionToken {
        try dbQueue.write { db in
            let device = try Self.ensureBrowserDevice(db, name: deviceName)
            let token = Self.randomToken()
            let now = Date()
            try db.execute(
                sql: "INSERT INTO session (tokenHash, deviceId, createdAt, expiresAt, lastUsedAt) VALUES (?, ?, ?, ?, ?)",
                arguments: [Self.hash(token), device.id, now, now.addingTimeInterval(ttl), now]
            )
            return SessionToken(value: token, deviceId: device.id)
        }
    }

    /// Validates a token and, if valid, slides the expiry forward and returns the device id.
    public func validateSession(_ token: String, ttl: TimeInterval = 30 * 86400) throws -> UUID? {
        try dbQueue.write { db in
            let hash = Self.hash(token)
            guard let row = try Row.fetchOne(
                db, sql: "SELECT deviceId, expiresAt FROM session WHERE tokenHash = ?", arguments: [hash])
            else { return nil }
            let expiresAt: Date = row["expiresAt"]
            let deviceId: UUID = row["deviceId"]
            let now = Date()
            if expiresAt < now {
                try db.execute(sql: "DELETE FROM session WHERE tokenHash = ?", arguments: [hash])
                return nil
            }
            try db.execute(sql: "UPDATE session SET lastUsedAt = ?, expiresAt = ? WHERE tokenHash = ?",
                           arguments: [now, now.addingTimeInterval(ttl), hash])
            try db.execute(sql: "UPDATE device SET lastSeen = ? WHERE id = ?", arguments: [now, deviceId])
            return deviceId
        }
    }

    public func deleteSession(_ token: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM session WHERE tokenHash = ?", arguments: [Self.hash(token)])
        }
    }

    /// Ends every session (CONCEPT.md: changing the password and "Sign out everywhere").
    public func deleteAllSessions() throws {
        try dbQueue.write { db in try db.execute(sql: "DELETE FROM session") }
    }

    public func sessionCount() throws -> Int {
        try dbQueue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM session") ?? 0 }
    }

    private static func ensureBrowserDevice(_ db: Database, name: String) throws -> Device {
        if let existing = try Device
            .filter(Column("kind") == DeviceKind.browser.rawValue && Column("name") == name)
            .fetchOne(db) {
            try db.execute(sql: "UPDATE device SET lastSeen = ? WHERE id = ?", arguments: [Date(), existing.id])
            return existing
        }
        var device = Device(name: name, kind: .browser)
        try device.insert(db)
        return device
    }

    /// 256 bits of randomness, URL-safe base64 without padding.
    private static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        var rng = SystemRandomNumberGenerator()
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255, using: &rng) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func hash(_ token: String) -> Data {
        Data(SHA256.hash(data: Data(token.utf8)))
    }
}
