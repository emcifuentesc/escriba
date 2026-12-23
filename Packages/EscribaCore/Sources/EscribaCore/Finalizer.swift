import Foundation
import Synchronization

/// One recorded track: the whole of a file, or one side (microphone or **Source App**) of a Live Session.
public struct AudioTrack: Sendable {
    public static let sampleRate = 16_000.0

    /// Whose voices a track holds, which decides how Finalize finds its Speakers.
    public enum Role: String, Sendable, Codable {
        /// Anyone: diarization finds the Speakers. A file, or the Source App side of a Live Session.
        case diarized
        /// The microphone of a Live Session: all of it is **Me**, never diarized.
        case me
    }

    /// 16 kHz mono in [-1, 1).
    public let samples: [Float]
    public let role: Role

    public init(samples: [Float], role: Role = .diarized) {
        self.samples = samples
        self.role = role
    }
}

/// The pass that turns a recording into a final Transcript: each track is diarized whole and transcribed in chunks,
/// every word goes to the Speaker whose turn it falls in, and Speakers are numbered by first appearance.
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
    private let diarizer: any Diarizer
    private let configuration: Configuration

    public init(transcriber: any Transcriber, diarizer: any Diarizer, configuration: Configuration = Configuration()) {
        self.transcriber = transcriber
        self.diarizer = diarizer
        self.configuration = configuration
    }

    /// Transcribes and diarizes every track and returns `prior` (which supplies the id, title, creation date,
    /// Original File, Library tracks and the number of Speakers to find) with its Speakers and Utterances replaced, recorded in `language`, and no
    /// corrections; `Refinalization(carryingOver:to:)` carries them over afterwards.
    /// Each track's voices are its own: the same person on two tracks is two Speakers. A `.me` track is not diarized:
    /// it is the single Speaker **Me**.
    /// `progress` gets the fraction of the work done, from 0 to 1. `checkpoint` is awaited before each chunk is
    /// transcribed, so a caller can hold the pass there, as the Queue does while it yields to Dictation.
    @concurrent
    public func finalize(
        tracks: [AudioTrack],
        language: Language,
        prior: Transcript,
        progress: @escaping @Sendable (Double) -> Void = { _ in },
        checkpoint: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> Transcript {
        let meter = ProgressMeter(trackLengths: tracks.map(\.samples.count), report: progress)
        var drafts: [Draft] = []
        var embeddings: [Voice: [Float]] = [:]

        for (index, track) in tracks.enumerated() {
            let diarization: Diarization
            let pieces: [Piece]
            switch track.role {
            case .diarized:
                // Diarization runs on the Neural Engine while the transcriber has the GPU, so the two overlap.
                async let diarizing = diarizer.diarize(track.samples, speakerCount: prior.speakerCount) { meter.diarized(index, fraction: $0) }
                pieces = try await transcribe(track, language: language, checkpoint: checkpoint) { meter.transcribed(index, samples: $0) }
                diarization = try await diarizing
            case .me:
                // No turns puts every word on one voice, the track's own.
                meter.diarized(index, fraction: 1)
                pieces = try await transcribe(track, language: language, checkpoint: checkpoint) { meter.transcribed(index, samples: $0) }
                diarization = Diarization(turns: [], embeddings: [:])
            }

            let turns = diarization.turns.sorted { ($0.start, $0.end, $0.speakerKey) < ($1.start, $1.end, $1.speakerKey) }
            drafts += group(pieces) { start, end in
                Voice(track: index, key: SpeakerAttribution.turn(from: start, to: end, in: turns)?.speakerKey)
            }
            for (key, embedding) in diarization.embeddings {
                embeddings[Voice(track: index, key: key)] = embedding
            }
        }

        drafts = withoutEcho(drafts, tracks: tracks)
        drafts.sort { ($0.start, $0.voice.track) < ($1.start, $1.voice.track) }
        var speakers: [Speaker] = []
        var ids: [Voice: Speaker.ID] = [:]
        func speaker(for voice: Voice) -> Speaker.ID {
            if let id = ids[voice] { return id }
            let speaker = Speaker(id: speakers.count + 1, embedding: embeddings[voice], role: tracks[voice.track].role)
            speakers.append(speaker)
            ids[voice] = speaker.id
            return speaker.id
        }
        let utterances = drafts.map { draft in
            Utterance(speaker: speaker(for: draft.voice), start: draft.start, end: draft.end, text: draft.text, words: draft.words)
        }
        // A Live Session's Transcript always includes Me, even when the microphone heard nothing.
        for index in tracks.indices where tracks[index].role == .me {
            _ = speaker(for: Voice(track: index, key: nil))
        }

        return Transcript(
            id: prior.id,
            title: prior.title,
            createdAt: prior.createdAt,
            language: language,
            stage: .finalized,
            speakers: speakers,
            utterances: utterances,
            originalFileBookmark: prior.originalFileBookmark,
            libraryTracks: prior.libraryTracks,
            speakerCount: prior.speakerCount,
            summary: prior.summary
        )
    }

    private func transcribe(
        _ track: AudioTrack,
        language: Language,
        checkpoint: () async throws -> Void,
        onChunk: (Int) -> Void
    ) async throws -> [Piece] {
        let ranges = ChunkPlan.ranges(
            in: track.samples,
            maxLength: samples(configuration.maxChunkSeconds),
            searchLength: samples(configuration.cutSearchSeconds)
        )
        var pieces: [Piece] = []
        for range in ranges {
            try await checkpoint()
            try Task.checkCancellation()
            let transcription = try await transcriber.transcribe(Array(track.samples[range]), language: language)
            pieces.append(Piece(transcription: transcription, range: range))
            onChunk(range.count)
        }
        return pieces
    }

    private func samples(_ seconds: TimeInterval) -> Int { Int(seconds * AudioTrack.sampleRate) }

    /// Drops the **Echo** of the other tracks from each `.me` track: Me never says what the Source App just said.
    private func withoutEcho(_ drafts: [Draft], tracks: [AudioTrack]) -> [Draft] {
        let system = drafts.filter { tracks[$0.voice.track].role == .diarized }.map(\.utterance)
        guard !system.isEmpty else { return drafts }
        let systemTracks = tracks.filter { $0.role == .diarized }
        return drafts.flatMap { draft in
            guard tracks[draft.voice.track].role == .me else { return [draft] }
            return EchoFilter.removingEcho(from: [draft.utterance], system: system)
                .filter { utterance in
                    !systemTracks.contains { EchoFilter.isFaintEcho(utterance, mic: tracks[draft.voice.track].samples, system: $0.samples) }
                }
                .map { Draft(voice: draft.voice, start: $0.start, end: $0.end, text: $0.text, words: $0.words) }
        }
    }

    /// One diarized voice: the diarizer's key, scoped to its track. `key` is nil when the diarizer heard no one.
    private struct Voice: Hashable {
        let track: Int
        let key: String?
    }

    /// An Utterance before its Speaker is numbered.
    private struct Draft {
        let voice: Voice
        let start: TimeInterval
        let end: TimeInterval
        let text: String
        let words: [TimedWord]

        var utterance: Utterance { Utterance(speaker: 0, start: start, end: end, text: text, words: words) }
    }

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

    /// Cuts the track's words into Utterances at pauses and wherever the voice changes. Chunks are contiguous and never
    /// overlap, so stitching is concatenation: an Utterance may span a chunk boundary and no word appears twice.
    private func group(_ pieces: [Piece], voice: (TimeInterval, TimeInterval) -> Voice) -> [Draft] {
        var drafts: [Draft] = []
        var current: [TimedWord] = []
        var currentVoice: Voice?

        func flush() {
            guard let first = current.first, let last = current.last, let currentVoice else { return }
            let text = current.map(\.text).joined(separator: " ")
            drafts.append(Draft(voice: currentVoice, start: first.start, end: last.end, text: text, words: current))
            current = []
        }

        for piece in pieces {
            let words = piece.words
            guard !words.isEmpty else {
                // Languages without word timestamps: the chunk's text is one Utterance spanning the chunk, and goes to
                // the voice heard most in it.
                flush()
                let text = piece.transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    drafts.append(Draft(voice: voice(piece.start, piece.end), start: piece.start, end: piece.end, text: text, words: []))
                }
                continue
            }
            for word in words {
                let wordVoice = voice(word.start, word.end)
                if let previous = current.last, let first = current.first,
                   wordVoice != currentVoice
                    || word.start - previous.end >= configuration.pauseSeconds
                    || (previous.end - first.start >= configuration.maxUtteranceSeconds && previous.endsSentence) {
                    flush()
                }
                current.append(word)
                currentVoice = wordVoice
            }
        }
        flush()
        return drafts
    }
}

/// Which diarization turn a stretch of speech belongs to.
enum SpeakerAttribution {
    /// The turn that overlaps `start...end` the longest. A span that overlaps none, such as a word in a gap between
    /// turns, goes to the nearest turn. Ties go to the earliest turn in `turns`, so callers sort them first.
    static func turn(from start: TimeInterval, to end: TimeInterval, in turns: [Diarization.Turn]) -> Diarization.Turn? {
        var best: (turn: Diarization.Turn, overlap: TimeInterval, distance: TimeInterval)?
        for turn in turns {
            let overlap = max(0, min(end, turn.end) - max(start, turn.start))
            let distance = max(0, turn.start - end, start - turn.end)
            if let current = best, overlap < current.overlap || (overlap == current.overlap && distance >= current.distance) {
                continue
            }
            best = (turn, overlap, distance)
        }
        return best?.turn
    }
}

/// Adds up transcription and diarization progress across tracks into one fraction that never goes back.
private final class ProgressMeter: Sendable {
    /// Diarization's share of each track's work: on an M3 Pro it takes about as long as transcription.
    private static let diarizationShare = 0.5

    private struct State {
        var transcribed: [Int]
        var diarized: [Double]
        var reported = 0.0
    }

    private let lengths: [Int]
    private let total: Double
    private let state: Mutex<State>
    private let report: @Sendable (Double) -> Void

    init(trackLengths: [Int], report: @escaping @Sendable (Double) -> Void) {
        lengths = trackLengths
        total = Double(max(1, trackLengths.reduce(0, +)))
        state = Mutex(State(transcribed: trackLengths.map { _ in 0 }, diarized: trackLengths.map { _ in 0 }))
        self.report = report
    }

    func transcribed(_ track: Int, samples: Int) {
        update { $0.transcribed[track] += samples }
    }

    func diarized(_ track: Int, fraction: Double) {
        update { $0.diarized[track] = max($0.diarized[track], min(fraction, 1)) }
    }

    private func update(_ change: (inout State) -> Void) {
        state.withLock { state in
            change(&state)
            var done = 0.0
            for track in lengths.indices {
                done += (1 - Self.diarizationShare) * Double(state.transcribed[track])
                done += Self.diarizationShare * state.diarized[track] * Double(lengths[track])
            }
            let fraction = min(1, done / total)
            guard fraction > state.reported else { return }
            state.reported = fraction
            report(fraction)
        }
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
