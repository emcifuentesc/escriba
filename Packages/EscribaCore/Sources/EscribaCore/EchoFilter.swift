import Foundation

/// Finds **Echo** in a Live Session: the Source App's speech that the microphone heard from the speakers. A microphone
/// word is an echo of the Source App when the Source App track has the same word at about the same time. A run of such
/// words is dropped from **Me**; the rest of the Utterance stays, so speech that overlaps the Source App's is kept.
/// Echo too faint to be transcribed the same on both tracks, such as headphones leaking into the microphone, is found
/// by its loudness instead.
public enum EchoFilter {
    /// How far apart in time the two tracks may place the same word: the room's delay plus the timestamps' jitter.
    static let maxLag: TimeInterval = 0.75
    /// A run of echoed words this long is Echo even inside a longer Utterance. Shorter runs are Echo only when they are
    /// the whole Utterance, so a single word Me happens to share with the Source App stays with Me.
    static let minRunWords = 2
    /// For an Utterance without word timestamps: the share of its words the Source App said at the same time.
    static let minSharedWords = 0.6
    /// How many times quieter than the Source App an Utterance must be on the microphone to be Echo: 18 dB. In a
    /// 46-minute call on headphones, leaked speech was 21 to 29 dB quieter than the Source App, and Me, speaking over
    /// it, 7 dB quieter at most.
    static let faintness: Float = 8

    /// Whether `mic` is entirely Echo of the Source App's Utterances in `system`.
    public static func isEcho(mic: Utterance, system: [Utterance]) -> Bool {
        removingEcho(from: [mic], system: system).isEmpty
    }

    /// `mic` without its Echo. An Utterance with Echo in the middle becomes the Utterances on either side of it.
    public static func removingEcho(from mic: [Utterance], system: [Utterance]) -> [Utterance] {
        mic.flatMap { utterance in
            let heard = system.filter { $0.start - maxLag <= utterance.end && utterance.start <= $0.end + maxLag }.flatMap(Token.all)
            guard !heard.isEmpty else { return [utterance] }
            guard !utterance.words.isEmpty else {
                let tokens = Token.all(in: utterance)
                let shared = tokens.filter { $0.isHeard(in: heard) }.count
                return !tokens.isEmpty && Double(shared) / Double(tokens.count) >= minSharedWords ? [] : [utterance]
            }
            return kept(utterance, echoed: utterance.words.map { Token(word: $0).isHeard(in: heard) })
        }
    }

    /// Whether the microphone was so much quieter than the Source App during `utterance` that what it picked up can
    /// only be Echo. `mic` and `system` are the two tracks' samples. Any speech of Me's in the Utterance makes it
    /// louder, so an Utterance that is partly Me's is kept.
    static func isFaintEcho(_ utterance: Utterance, mic: [Float], system: [Float]) -> Bool {
        let heard = loudness(of: system, from: utterance.start, to: utterance.end)
        return heard > 0 && loudness(of: mic, from: utterance.start, to: utterance.end) * faintness <= heard
    }

    /// The RMS of a stretch of a track; 0 past its end.
    private static func loudness(of samples: [Float], from start: TimeInterval, to end: TimeInterval) -> Float {
        let range = (Int(start * AudioTrack.sampleRate)..<max(Int(start * AudioTrack.sampleRate), Int(end * AudioTrack.sampleRate)))
            .clamped(to: samples.indices)
        guard !range.isEmpty else { return 0 }
        return (samples[range].reduce(0) { $0 + $1 * $1 } / Float(range.count)).squareRoot()
    }

    /// The parts of `utterance` outside its Echo runs. A run allows one unmatched word between echoed words, which is
    /// the two tracks hearing the same word differently.
    private static func kept(_ utterance: Utterance, echoed: [Bool]) -> [Utterance] {
        var isEcho = [Bool](repeating: false, count: echoed.count)
        var index = 0
        while index < echoed.count {
            guard echoed[index] else {
                index += 1
                continue
            }
            var end = index + 1
            var matched = 1
            while end < echoed.count {
                if echoed[end] {
                    matched += 1
                    end += 1
                } else if end + 1 < echoed.count, echoed[end + 1] {
                    end += 1
                } else {
                    break
                }
            }
            if matched >= minRunWords || (index == 0 && end == echoed.count) {
                isEcho.replaceSubrange(index..<end, with: repeatElement(true, count: end - index))
            }
            index = end
        }
        guard isEcho.contains(true) else { return [utterance] }

        var pieces: [[TimedWord]] = [[]]
        for (word, echo) in zip(utterance.words, isEcho) {
            if echo {
                if !pieces[pieces.count - 1].isEmpty { pieces.append([]) }
            } else {
                pieces[pieces.count - 1].append(word)
            }
        }
        return pieces.compactMap { words in
            guard let first = words.first, let last = words.last else { return nil }
            return Utterance(speaker: utterance.speaker, start: first.start, end: last.end, text: words.map(\.text).joined(separator: " "), words: words)
        }
    }

    /// A word, compared without case, accents or punctuation, and the time it was spoken. Without word timestamps,
    /// each word of an Utterance spans the whole Utterance.
    private struct Token {
        let text: String
        let start: TimeInterval
        let end: TimeInterval

        init(word: TimedWord) {
            self.init(word.text, start: word.start, end: word.end)
        }

        init(_ text: String, start: TimeInterval, end: TimeInterval) {
            self.text = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
            self.start = start
            self.end = end
        }

        static func all(in utterance: Utterance) -> [Token] {
            guard utterance.words.isEmpty else { return utterance.words.map(Token.init(word:)).filter { !$0.text.isEmpty } }
            return utterance.text.split(whereSeparator: \.isWhitespace)
                .map { Token(String($0), start: utterance.start, end: utterance.end) }
                .filter { !$0.text.isEmpty }
        }

        func isHeard(in heard: [Token]) -> Bool {
            !text.isEmpty && heard.contains { $0.text == text && $0.start - EchoFilter.maxLag <= end && start <= $0.end + EchoFilter.maxLag }
        }
    }
}
