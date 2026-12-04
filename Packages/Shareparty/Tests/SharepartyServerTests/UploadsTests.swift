import Foundation
import Testing
@testable import SharepartyServer

@Suite struct UploadsTests {
    @Test func removeStoredFileDeletesThePerShareFolder() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("shareparty-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let uploads = Uploads(directory: base)
        let id = UUID()
        let fileURL = try uploads.makeFile(shareID: id, name: "photo.jpg")
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        uploads.removeStoredFile(at: fileURL.path)

        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        // The per-share folder is removed too, not just the file.
        #expect(!FileManager.default.fileExists(atPath: fileURL.deletingLastPathComponent().path))
    }

    @Test func removeStoredFileWorksAfterTheInboxFolderChanged() throws {
        // A file created under one folder is still purged by its recorded path even when a new Uploads
        // points at a different folder — the case that matters when the inbox folder was changed.
        let oldDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sp-old-\(UUID().uuidString)", isDirectory: true)
        let newDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sp-new-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: oldDir)
            try? FileManager.default.removeItem(at: newDir)
        }

        let id = UUID()
        let fileURL = try Uploads(directory: oldDir).makeFile(shareID: id, name: "a.bin")
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        // A controller now pointing at a different folder still purges the old file by its stored path.
        Uploads(directory: newDir).removeStoredFile(at: fileURL.path)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }
}
