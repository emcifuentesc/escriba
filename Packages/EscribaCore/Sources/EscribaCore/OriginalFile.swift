import Foundation

/// The user's audio or video file behind a File Transcription. The Library keeps a bookmark to it, never a copy,
/// so it is still found after the user moves or renames it.
public enum OriginalFile {
    public static func bookmark(_ url: URL) throws -> Data {
        try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Nil once the file has been deleted.
    public static func resolve(_ bookmark: Data) -> URL? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], bookmarkDataIsStale: &isStale),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}
