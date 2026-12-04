import Foundation

/// Where uploaded files are stored and how large they may be (CONCEPT.md "Upload … into the inbox
/// folder"). Each upload goes into its own subfolder named by the share id, so two files with the
/// same name never collide and withdrawing one removes exactly its folder.
public struct Uploads: Sendable {
    public let directory: URL
    public let maxBytes: Int

    public init(directory: URL, maxBytes: Int = 2 << 30) {
        self.directory = directory
        self.maxBytes = maxBytes
    }

    /// A throwaway default (the system temp folder); the app points this at Application Support.
    public static var temporary: Uploads {
        Uploads(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("shareparty-uploads", isDirectory: true))
    }

    /// Strips any path components and control characters from a client-supplied file name, so a
    /// name like `../../etc/passwd` can never escape the upload folder.
    public func sanitizedName(_ raw: String) -> String {
        let lastComponent = (raw as NSString).lastPathComponent
        let cleaned = lastComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let safe = cleaned.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint
            && $0 != "\u{0}" }.map(String.init).joined()
        return safe.isEmpty ? "upload" : String(safe.prefix(200))
    }

    /// Creates the per-share folder and an empty file to stream into, returning its URL.
    public func makeFile(shareID: UUID, name: String) throws -> URL {
        let folder = directory.appendingPathComponent(shareID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileURL = folder.appendingPathComponent(sanitizedName(name))
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        return fileURL
    }

    /// Removes a stored upload (its whole per-share folder). Safe to call when already gone.
    public func removeFile(shareID: UUID) {
        let folder = directory.appendingPathComponent(shareID.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
    }

    /// Removes a stored upload by its recorded path, deleting the per-share folder that contains it.
    /// Use this to purge on withdraw: `makeFile` always nests the file one folder deep
    /// (…/<shareID>/<name>), so the parent is exactly that per-share folder. Unlike `removeFile`, this
    /// works even after the inbox folder was changed, because it does not reconstruct the path from
    /// the current `directory`. Safe to call when already gone.
    public func removeStoredFile(at storedPath: String) {
        let folder = (storedPath as NSString).deletingLastPathComponent
        guard !folder.isEmpty, folder != "/" else { return }
        try? FileManager.default.removeItem(atPath: folder)
    }
}
