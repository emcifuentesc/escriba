import Foundation
import Synchronization
import Testing
@testable import EscribaCore

@Suite struct FinalizerTests {
    static let rate = 16_000

    @Test func longAudioIsChunkedUnderTheEngineLimitAndStitchedWithoutLostOrDuplicatedWords() async throws {
        let speech = SyntheticSpeech(wordCount: 160)
        #expect(speech.duration > 100)
        let transcriber = WordSampleTranscriber()

        let transcript = try await Finalizer(transcriber: transcriber, diarizer: OneVoiceDiarizer())
            .finalize(tracks: [speech.track], language: .english, prior: Transcript(title: "Talk", language: .english))

        let chunks = transcriber.chunkLengths
        #expect(chunks.count >= 4)
        #expect(chunks.allSatisfy { $0 <= 30 * Self.rate })
        #expect(chunks.reduce(0, +) == speech.track.samples.count)

        let words = transcript.utterances.flatMap(\.words)
        #expect(words.map(\.text) == speech.words.map(\.text))
        for (word, expected) in zip(words, speech.words) {
            #expect(abs(word.start - expected.start) < 0.001 && abs(word.end - expected.end) < 0.001)
        }
    }

    @Test func theCheckpointIsAwaitedBeforeEveryChunkAndCanStopThePass() async throws {
        let speech = SyntheticSpeech(wordCount: 160)
        let transcriber = WordSampleTranscriber()
        let checkpoints = Mutex(0)
        let finalizer = Finalizer(transcriber: transcriber, diarizer: OneVoiceDiarizer())
        let prior = Transcript(title: "Talk", language: .english)

        _ = try await finalizer.finalize(tracks: [speech.track], language: .english, prior: prior, checkpoint: {
            checkpoints.withLock { $0 += 1 }
        })
        let chunks = transcriber.chunkLengths.count
        #expect(checkpoints.withLock { $0 } == chunks)

        await #expect(throws: CancellationError.self) {
            try await finalizer.finalize(tracks: [speech.track], language: .english, prior: prior, checkpoint: {
                guard checkpoints.withLock({ $0 += 1; return $0 }) <= chunks + 1 else { throw CancellationError() }
            })
        }
        #expect(transcriber.chunkLengths.count == chunks + 1)
    }

    @Test func recordsTheLanguageTheSpeakerAndThePriorIdentity() async throws {
        let prior = Transcript(title: "Interview", language: .auto, originalFileBookmark: Data([1, 2, 3]))

        let transcript = try await Finalizer(transcriber: WordSampleTranscriber(), diarizer: OneVoiceDiarizer())
            .finalize(tracks: [SyntheticSpeech(wordCount: 20).track], language: .spanish, prior: prior)

        #expect(transcript.language == .spanish)
        #expect(transcript.speakers == [Speaker(id: 1, embedding: OneVoiceDiarizer.embedding)])
        #expect(transcript.speakers.first?.name == "Speaker 1")
        #expect(transcript.utterances.allSatisfy { $0.speaker == 1 })
        #expect(transcript.id == prior.id)
        #expect(transcript.title == prior.title)
        #expect(transcript.createdAt == prior.createdAt)
        #expect(transcript.originalFileBookmark == prior.originalFileBookmark)
    }

    @Test func utterancesEndAtPausesAndKeepTheirWordsText() async throws {
        let speech = SyntheticSpeech(gaps: [0.2, 0.3, 1.5, 0.2, 0.9, 0.1])

        let transcript = try await Finalizer(transcriber: WordSampleTranscriber(), diarizer: OneVoiceDiarizer())
            .finalize(tracks: [speech.track], language: .english, prior: Transcript(title: "", language: .english))

        #expect(transcript.utterances.map(\.text) == ["w0 w1 w2", "w3 w4", "w5 w6"])
        let first = try #require(transcript.utterances.first)
        #expect(first.start == first.words.first?.start)
        #expect(first.end == first.words.last?.end)
    }

    @Test func languagesWithoutWordTimesGetOneUtterancePerChunk() async throws {
        let speech = SyntheticSpeech(wordCount: 100)

        let transcript = try await Finalizer(transcriber: WordSampleTranscriber(wordTimes: false), diarizer: OneVoiceDiarizer())
            .finalize(tracks: [speech.track], language: .japanese, prior: Transcript(title: "", language: .japanese))

        #expect(transcript.utterances.count >= 3)
        #expect(transcript.utterances.allSatisfy { $0.words.isEmpty })
        #expect(transcript.utterances.map(\.text).joined(separator: " ") == speech.words.map(\.text).joined(separator: " "))
        let contiguous = zip(transcript.utterances, transcript.utterances.dropFirst()).allSatisfy { $0.end == $1.start }
        #expect(contiguous)
    }

    @Test func reportsProgressUpToOne() async throws {
        let reported = Mutex<[Double]>([])

        _ = try await Finalizer(transcriber: WordSampleTranscriber(), diarizer: OneVoiceDiarizer())
            .finalize(tracks: [SyntheticSpeech(wordCount: 100).track], language: .english,
                      prior: Transcript(title: "", language: .english)) { fraction in
                reported.withLock { $0.append(fraction) }
            }

        let fractions = reported.withLock { $0 }
        #expect(fractions.count >= 3)
        #expect(fractions == fractions.sorted())
        #expect(fractions.last == 1)
    }

    @Test func silenceGivesNoUtterances() async throws {
        let silence = AudioTrack(samples: [Float](repeating: 0, count: 5 * Self.rate))

        let transcript = try await Finalizer(transcriber: WordSampleTranscriber(), diarizer: OneVoiceDiarizer())
            .finalize(tracks: [silence], language: .auto, prior: Transcript(title: "", language: .auto))

        #expect(transcript.utterances.isEmpty)
        #expect(transcript.speakers.isEmpty)
    }

    @Test func chunksCutInTheMiddleOfTheQuietestStretch() {
        var samples = [Float](repeating: 0.5, count: 40 * Self.rate)
        let silence = (25 * Self.rate)..<(26 * Self.rate)
        for i in silence { samples[i] = 0 }

        let ranges = ChunkPlan.ranges(in: samples, maxLength: 30 * Self.rate, searchLength: 10 * Self.rate)

        #expect(ranges.count == 2)
        let cut = ranges[0].upperBound
        #expect(abs(cut - (silence.lowerBound + silence.upperBound) / 2) <= ChunkPlan.step)
        #expect(ranges[1] == cut..<samples.count)
    }

    @Test func chunksCoverAudioWithoutAnySilence() {
        let samples = [Float](repeating: 0.5, count: 95 * Self.rate)

        let ranges = ChunkPlan.ranges(in: samples, maxLength: 30 * Self.rate, searchLength: 10 * Self.rate)

        #expect(ranges.first?.lowerBound == 0)
        #expect(ranges.last?.upperBound == samples.count)
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        #expect(ranges.allSatisfy { !$0.isEmpty && $0.count <= 30 * Self.rate })
    }
}

/// Words as constant runs of samples separated by silence. A word's value encodes its index, so the fake
/// transcriber can name every word it hears and the test can tell a lost or repeated word from the right one.
struct SyntheticSpeech {
    static let wordSeconds = 0.4

    let track: AudioTrack
    let words: [TimedWord]

    var duration: TimeInterval { Double(track.samples.count) / AudioTrack.sampleRate }

    init(wordCount: Int) {
        self.init(gaps: (0..<wordCount - 1).map { [0.15, 0.3, 0.5, 1.0, 0.2][$0 % 5] })
    }

    /// `gaps` are the silences between consecutive words, in seconds.
    init(gaps: [TimeInterval]) {
        var samples = [Float](repeating: 0, count: 8_000)
        var words: [TimedWord] = []
        for (index, gap) in (gaps + [0.5]).enumerated() {
            let start = samples.count
            samples += [Float](repeating: Float(index + 1) / 1000, count: Int(Self.wordSeconds * AudioTrack.sampleRate))
            words.append(TimedWord(text: "w\(index)", start: Double(start) / 16_000, end: Double(samples.count) / 16_000))
            samples += [Float](repeating: 0, count: Int(gap * AudioTrack.sampleRate))
        }
        track = AudioTrack(samples: samples)
        self.words = words
    }
}

final class WordSampleTranscriber: Transcriber {
    private let wordTimes: Bool
    private let calls = Mutex<[Int]>([])

    init(wordTimes: Bool = true) {
        self.wordTimes = wordTimes
    }

    var chunkLengths: [Int] { calls.withLock { $0 } }

    func transcribe(_ samples: [Float], language: Language) async throws -> Transcription {
        calls.withLock { $0.append(samples.count) }
        var words: [TimedWord] = []
        var runStart: Int?
        for i in 0...samples.count {
            let value = i < samples.count ? samples[i] : 0
            if value != 0, runStart == nil { runStart = i }
            if value == 0, let start = runStart {
                let index = Int((samples[start] * 1000).rounded()) - 1
                words.append(TimedWord(text: "w\(index)", start: Double(start) / 16_000, end: Double(i) / 16_000))
                runStart = nil
            }
        }
        return Transcription(text: words.map(\.text).joined(separator: " "), words: wordTimes ? words : [])
    }
}
