import Foundation

/// How Shortcuts, Spotlight and Siri pick Transcripts from the Library: by id, by what the user types, or the newest.
public struct TranscriptPicker {
    private let transcripts: [Transcript]

    public init(_ transcripts: [Transcript]) {
        self.transcripts = transcripts
    }

    /// The Transcripts still in the Library, in the order of `ids`.
    public func transcripts(for ids: [Transcript.ID]) -> [Transcript] {
        let byID = Dictionary(transcripts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    /// The Transcripts whose title or text has every word of `text`, newest first, as the Library's search finds them.
    public func matching(_ text: String) -> [Transcript] {
        LibrarySearch().results(for: LibraryQuery(text), in: newestFirst)
    }

    public var newestFirst: [Transcript] {
        transcripts.sorted { $0.createdAt > $1.createdAt }
    }

    /// The newest Finalized Transcript. Draft Transcripts are skipped, since their Speakers and text are still temporary.
    public var latest: Transcript? {
        transcripts.filter { $0.stage == .finalized }.max { $0.createdAt < $1.createdAt }
    }
}
