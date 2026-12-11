import Foundation

/// What the user typed in the Library's search field. Every word must appear in the Transcript's title or in one of
/// its Utterances, ignoring case and accents, so "reunion" finds "Reunión".
public struct LibraryQuery: Sendable, Equatable {
    fileprivate let terms: [[UInt8]]

    public init(_ text: String) {
        terms = text.split(whereSeparator: \.isWhitespace).map { Array(fold(String($0)).utf8) }
    }

    /// An empty query matches every Transcript.
    public var isEmpty: Bool { terms.isEmpty }
}

/// Filters the Library by a `LibraryQuery`. Comparing case- and accent-insensitively Utterance by Utterance takes
/// seconds over a few hundred hour-long Transcripts, so each Transcript's title and text are folded once into bytes and
/// searched as such; a fold is reused until that Transcript's title or Utterances change.
public final class LibrarySearch {
    private var entries: [Transcript.ID: Entry] = [:]

    public init() {}

    /// The Transcripts the query matches, in their given order.
    public func results(for query: LibraryQuery, in transcripts: [Transcript]) -> [Transcript] {
        guard !query.isEmpty else { return transcripts }
        var current: [Transcript.ID: Entry] = [:]
        let matches = transcripts.filter { transcript in
            let entry = entries[transcript.id].flatMap { $0.isFolded(transcript) ? $0 : nil } ?? Entry(transcript)
            current[transcript.id] = entry
            return entry.contains(query)
        }
        entries = current
        return matches
    }

    private struct Entry {
        let title: String
        let utterances: [Utterance]
        /// The title and every Utterance, folded, one per line so no word spans two of them.
        let folded: [UInt8]

        init(_ transcript: Transcript) {
            title = transcript.title
            utterances = transcript.utterances
            folded = Array(fold(([title] + utterances.map(\.text)).joined(separator: "\n")).utf8)
        }

        func isFolded(_ transcript: Transcript) -> Bool {
            title == transcript.title && utterances == transcript.utterances
        }

        func contains(_ query: LibraryQuery) -> Bool {
            folded.withUnsafeBytes { haystack in
                query.terms.allSatisfy { term in
                    term.withUnsafeBytes { memmem(haystack.baseAddress, haystack.count, $0.baseAddress, $0.count) != nil }
                }
            }
        }
    }
}

private func fold(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).precomposedStringWithCanonicalMapping
}
