import Foundation

/// The user's audio or video file behind a File Transcription. The Library keeps a bookmark to it, never a copy,
/// so it is still found after the user moves or renames it.
public enum OriginalFile {
    public struct Resolved: Equatable, Sendable {
        public let url: URL
        /// A new bookmark to store when the old one still found the file but is stale, as it is after a move or rename.
        public let refreshedBookmark: Data?
    }

    public static func bookmark(_ url: URL) throws -> Data {
        try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Nil once the file has been deleted, including moved to the Trash: that is how Finder deletes.
    public static func resolve(_ bookmark: Data) -> Resolved? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], bookmarkDataIsStale: &isStale),
              FileManager.default.fileExists(atPath: url.path),
              !url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) else { return nil }
        return Resolved(url: url, refreshedBookmark: isStale ? try? Self.bookmark(url) : nil)
    }
}
