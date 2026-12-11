import Foundation

/// One recorded track: the whole of a file, or one side (microphone or **Source App**) of a Live Session.
public struct AudioTrack: Sendable {
    public static let sampleRate = 16_000.0

    /// 16 kHz mono in [-1, 1).
    public let samples: [Float]

    public init(samples: [Float]) {
        self.samples = samples
    }
}

/// The pass that turns a recording into a final Transcript. Diarization arrives with #7; until then every
/// Utterance belongs to one Speaker.
public struct Finalizer: Sendable {
    public struct Configuration: Sendable {
        /// The engine aligns clips up to 35 s and splits anything over 30 s itself, so chunks stay at or under 30 s
        /// and the engine never cuts one again behind our back.
        public var maxChunkSeconds: TimeInterval = 30
        /// How far back from the longest allowed cut to look for the quietest point.
        public var cutSearchSeconds: TimeInterval = 10
        /// A silence at least this long between two words starts a new Utterance.
        public var pauseSeconds: TimeInterval = 0.8
        /// Past this length an Utterance also ends at the next sentence end, so a long monologue stays readable.
        public var maxUtteranceSeconds: TimeInterval = 20

        public init() {}
    }

    private let transcriber: any Transcriber
    private let configuration: Configuration

    public init(transcriber: any Transcriber, configuration: Configuration = Configuration()) {
        self.transcriber = transcriber
        self.configuration = configuration
    }

    /// Transcribes every track and returns `prior` (which supplies the id, title, creation date and Original File)
    /// with its Speakers and Utterances replaced, recorded in `language`.
    /// `progress` gets the fraction of audio done, from 0 to 1.
    @concurrent
    public func finalize(
        tracks: [AudioTrack],
        language: Language,
        prior: Transcript,
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> Transcript {
        let plans = tracks.map { track in
            (track, ChunkPlan.ranges(
                in: track.samples,
                maxLength: samples(configuration.maxChunkSeconds),
                searchLength: samples(configuration.cutSearchSeconds)
            ))
        }
        let total = max(1, plans.reduce(0) { $0 + $1.0.samples.count })
        var done = 0
        var utterances: [Utterance] = []

        for (track, ranges) in plans {
            var pieces: [Piece] = []
            for range in ranges {
                try Task.checkCancellation()
                let transcription = try await transcriber.transcribe(Array(track.samples[range]), language: language)
                pieces.append(Piece(transcription: transcription, range: range))
                done += range.count
                progress(Double(done) / Double(total))
            }
            utterances += group(pieces, speaker: Self.onlySpeaker.id)
        }

        return Transcript(
            id: prior.id,
            title: prior.title,
            createdAt: prior.createdAt,
            language: language,
            speakers: [Self.onlySpeaker],
            utterances: utterances.sorted { $0.start < $1.start },
            originalFileBookmark: prior.originalFileBookmark
        )
    }

    static let onlySpeaker = Speaker(id: 1)

    private func samples(_ seconds: TimeInterval) -> Int { Int(seconds * AudioTrack.sampleRate) }

    /// One chunk's transcription, placed at its position in the track.
    private struct Piece {
        let transcription: Transcription
        let range: Range<Int>

        var start: TimeInterval { Double(range.lowerBound) / AudioTrack.sampleRate }
        var end: TimeInterval { Double(range.upperBound) / AudioTrack.sampleRate }

        /// Words with times measured from the start of the track instead of the chunk.
        var words: [TimedWord] {
            transcription.words.map { TimedWord(text: $0.text, start: $0.start + start, end: $0.end + start) }
        }
    }

    /// Cuts the track's words into Utterances at pauses. Chunks are contiguous and never overlap, so stitching is
    /// concatenation: an Utterance may span a chunk boundary and no word appears twice.
    private func group(_ pieces: [Piece], speaker: Speaker.ID) -> [Utterance] {
        var utterances: [Utterance] = []
        var current: [TimedWord] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let text = current.map(\.text).joined(separator: " ")
            utterances.append(Utterance(speaker: speaker, start: first.start, end: last.end, text: text, words: current))
            current = []
        }

        for piece in pieces {
            let words = piece.words
            guard !words.isEmpty else {
                // Languages without word timestamps: the chunk's text is one Utterance spanning the chunk.
                flush()
                let text = piece.transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    utterances.append(Utterance(speaker: speaker, start: piece.start, end: piece.end, text: text, words: []))
                }
                continue
            }
            for word in words {
                if let previous = current.last, let first = current.first,
                   word.start - previous.end >= configuration.pauseSeconds
                    || (previous.end - first.start >= configuration.maxUtteranceSeconds && previous.endsSentence) {
                    flush()
                }
                current.append(word)
            }
        }
        flush()
        return utterances
    }
}

private extension TimedWord {
    var endsSentence: Bool { text.last.map { ".?!…。？！".contains($0) } ?? false }
}

/// Where to cut a track into chunks the engine can take in one pass.
enum ChunkPlan {
    /// Energy is measured over 100 ms windows, as the engine does when it splits.
    static let window = 1_600
    static let step = window / 4

    /// Contiguous ranges covering `samples`, each at most `maxLength` long. Each cut falls at the quietest
    /// 100 ms within `searchLength` before the longest allowed cut, in the middle of that silence.
    static func ranges(in samples: [Float], maxLength: Int, searchLength: Int) -> [Range<Int>] {
        precondition(maxLength > window && searchLength >= window)
        var ranges: [Range<Int>] = []
        var start = 0
        while samples.count - start > maxLength {
            let cut = quietestCut(in: samples, from: start + maxLength - min(searchLength, maxLength - window), to: start + maxLength)
            ranges.append(start..<cut)
            start = cut
        }
        if start < samples.count { ranges.append(start..<samples.count) }
        return ranges
    }

    private static func quietestCut(in samples: [Float], from lower: Int, to upper: Int) -> Int {
        let positions = Array(stride(from: lower, through: upper - window, by: step))
        let energies = positions.map { position in
            var sum: Float = 0
            for sample in samples[position..<position + window] { sum += sample * sample }
            return sum
        }
        let quietest = energies.indices.min { energies[$0] < energies[$1] }!
        let floor = energies[quietest] * 1.01 + 1e-9
        var first = quietest, last = quietest
        while first > 0, energies[first - 1] <= floor { first -= 1 }
        while last < energies.count - 1, energies[last + 1] <= floor { last += 1 }
        let cut = (positions[first] + positions[last] + window) / 2
        return min(max(cut, lower + 1), upper)
    }
}
