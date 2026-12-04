import Foundation
import GRDB

// The data model from CONCEPT.md "Data model & HTTP API": a Share is the shared content, an Event
// is everything that happens to it, and the activity log is the events grouped by share.

public enum ShareKind: String, Codable, Sendable {
    case fileRef   // a reference (security-scoped bookmark) to a file on the Mac, no copy
    case upload    // a file uploaded from another device, stored in the inbox
    case text
}

public enum EventAction: String, Codable, Sendable {
    case shared
    case downloaded
    case copied
    case revoked
    case purged    // an upload's file was deleted from the Mac
}

public enum DeviceKind: String, Codable, Sendable {
    case mac       // the Mac itself, a fixed device
    case browser   // another device that signed in through the web UI
}

public struct Share: Codable, Identifiable, Sendable, FetchableRecord, MutablePersistableRecord {
    public var id: UUID
    public var kind: ShareKind
    public var title: String?
    public var text: String?           // only for .text
    public var bookmark: Data?         // only for .fileRef
    public var storedPath: String?     // only for .upload
    public var size: Int64?
    public var contentType: String?
    public var originDeviceId: UUID
    public var createdAt: Date
    public var revokedAt: Date?

    public static let databaseTableName = "share"

    public init(id: UUID = UUID(), kind: ShareKind, title: String? = nil, text: String? = nil,
                bookmark: Data? = nil, storedPath: String? = nil, size: Int64? = nil,
                contentType: String? = nil, originDeviceId: UUID, createdAt: Date = Date(),
                revokedAt: Date? = nil) {
        self.id = id; self.kind = kind; self.title = title; self.text = text
        self.bookmark = bookmark; self.storedPath = storedPath; self.size = size
        self.contentType = contentType; self.originDeviceId = originDeviceId
        self.createdAt = createdAt; self.revokedAt = revokedAt
    }
}

public struct Event: Codable, Identifiable, Sendable, FetchableRecord, MutablePersistableRecord {
    public var id: UUID
    public var shareId: UUID
    public var action: EventAction
    public var deviceId: UUID?
    public var ip: String?
    public var userAgent: String?
    public var at: Date

    public static let databaseTableName = "event"

    public init(id: UUID = UUID(), shareId: UUID, action: EventAction, deviceId: UUID? = nil,
                ip: String? = nil, userAgent: String? = nil, at: Date = Date()) {
        self.id = id; self.shareId = shareId; self.action = action; self.deviceId = deviceId
        self.ip = ip; self.userAgent = userAgent; self.at = at
    }
}

public struct Device: Codable, Identifiable, Sendable, FetchableRecord, MutablePersistableRecord {
    public var id: UUID
    public var name: String
    public var kind: DeviceKind
    public var firstSeen: Date
    public var lastSeen: Date

    public static let databaseTableName = "device"

    public init(id: UUID = UUID(), name: String, kind: DeviceKind,
                firstSeen: Date = Date(), lastSeen: Date = Date()) {
        self.id = id; self.name = name; self.kind = kind
        self.firstSeen = firstSeen; self.lastSeen = lastSeen
    }
}

/// A share with its events, newest events last — the unit the activity log is built from.
public struct LogEntry: Codable, Identifiable, Sendable {
    public var share: Share
    public var events: [Event]
    public var id: UUID { share.id }

    public init(share: Share, events: [Event]) {
        self.share = share
        self.events = events
    }
}
