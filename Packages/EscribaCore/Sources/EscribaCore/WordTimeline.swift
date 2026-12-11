import Foundation

/// A word within a Transcript: its Utterance's index and its index among that Utterance's words.
public struct WordPosition: Hashable, Sendable {
    public let utterance: Int
    public let word: Int

    public init(utterance: Int, word: Int) {
        self.utterance = utterance
        self.word = word
    }
}

/// Finds the word being spoken at a playback time, by binary search over word start times.
public struct WordTimeline: Sendable {
    private struct Entry: Sendable {
        let start: TimeInterval
        /// A word stays current through the pause before the next word of its Utterance, so the highlight
        /// doesn't flicker between words; after an Utterance's last word, nothing is current.
        let until: TimeInterval
        let position: WordPosition
    }

    /// Sorted by start: Utterances of different Speakers may overlap.
    private let entries: [Entry]

    public init(_ utterances: [Utterance]) {
        var entries: [Entry] = []
        for (u, utterance) in utterances.enumerated() {
            let words = utterance.words
            for (w, word) in words.enumerated() {
                let next = w + 1 < words.count ? words[w + 1].start : word.end
                entries.append(Entry(start: word.start, until: max(word.end, next), position: WordPosition(utterance: u, word: w)))
            }
        }
        self.entries = entries.sorted { $0.start < $1.start }
    }

    public func word(at time: TimeInterval) -> WordPosition? {
        var low = 0
        var high = entries.count
        while low < high {
            let mid = (low + high) / 2
            if entries[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0, time < entries[low - 1].until else { return nil }
        return entries[low - 1].position
    }
}
