import Foundation
import Synchronization
import Testing
@testable import EscribaCore

@Suite struct DiarizationTests {
    @Test func voicesBeyondTheCountJoinTheOnesTheySoundLike() {
        let heard = Diarization(
            turns: [
                .init(speakerKey: "ana", start: 0, end: 10), .init(speakerKey: "scrap", start: 10, end: 11),
                .init(speakerKey: "ben", start: 11, end: 20), .init(speakerKey: "cough", start: 20, end: 20.5),
            ],
            embeddings: ["ana": [1, 0], "ben": [0, 1], "scrap": [0.2, 0.9], "cough": [0.9, 0.1]]
        )

        let merged = heard.merged(downTo: 2)

        #expect(merged.turns.map(\.speakerKey) == ["ana", "ben", "ben", "ana"])
        #expect(merged.turns.map(\.start) == heard.turns.map(\.start))
        #expect(Set(merged.embeddings.keys) == ["ana", "ben"])
        #expect(cosineSimilarity(merged.embeddings["ben"]!, [0, 1]) > 0.99)
        #expect(heard.merged(downTo: 4) == heard)
    }

    /// Six words, 0.4 s each with 0.2 s between them: w0 at 0.5–0.9 s, w1 at 1.1–1.5 s, … w5 at 3.5–3.9 s.
    static let sixWords = SyntheticSpeech(gaps: [0.2, 0.2, 0.2, 0.2, 0.2])

    static func finalize(_ speech: SyntheticSpeech, _ diarizer: any Diarizer, language: Language = .english) async throws -> Transcript {
        try await Finalizer(transcriber: WordSampleTranscriber(wordTimes: language.hasWordTimestamps), diarizer: diarizer)
            .finalize(tracks: [speech.track], language: language, prior: Transcript(title: "", language: language))
    }

    @Test func aChangeOfSpeakerEndsAnUtteranceEvenWithoutAPause() async throws {
        let diarizer = ScriptedDiarizer(
            [("spk_b", 0.4, 2.2), ("spk_a", 2.2, 4.0)],
            embeddings: ["spk_a": [1, 0], "spk_b": [0, 1]]
        )

        let transcript = try await Self.finalize(Self.sixWords, diarizer)

        #expect(transcript.utterances.map(\.text) == ["w0 w1 w2", "w3 w4 w5"])
        #expect(transcript.utterances.map(\.speaker) == [1, 2])
        #expect(transcript.speakers == [Speaker(id: 1, embedding: [0, 1]), Speaker(id: 2, embedding: [1, 0])])
    }

    @Test func speakersAreNumberedByFirstAppearanceAndKeepTheirNumberWhenTheyReturn() async throws {
        let diarizer = ScriptedDiarizer([("S9", 0.4, 1.6), ("S1", 1.6, 2.8), ("S9", 2.8, 4.0)])

        let transcript = try await Self.finalize(Self.sixWords, diarizer)

        #expect(transcript.utterances.map(\.text) == ["w0 w1", "w2 w3", "w4 w5"])
        #expect(transcript.utterances.map(\.speaker) == [1, 2, 1])
        #expect(transcript.speakers.map(\.id) == [1, 2])
    }

    @Test func wordsBetweenTurnsGoToTheNearestTurn() async throws {
        let diarizer = ScriptedDiarizer([("A", 0.4, 1.0), ("B", 3.4, 4.0)])

        let transcript = try await Self.finalize(Self.sixWords, diarizer)

        #expect(transcript.utterances.map(\.text) == ["w0 w1 w2", "w3 w4 w5"])
        #expect(transcript.utterances.map(\.speaker) == [1, 2])
    }

    @Test func aWordAcrossATurnBoundaryGoesToTheTurnItOverlapsMost() {
        let turns = [Diarization.Turn(speakerKey: "A", start: 0, end: 1), Diarization.Turn(speakerKey: "B", start: 1, end: 2)]

        #expect(SpeakerAttribution.turn(from: 0.8, to: 1.3, in: turns)?.speakerKey == "B")
        #expect(SpeakerAttribution.turn(from: 0.6, to: 1.1, in: turns)?.speakerKey == "A")
        #expect(SpeakerAttribution.turn(from: 0.75, to: 1.25, in: turns)?.speakerKey == "A", "a tie goes to the earlier turn")
        #expect(SpeakerAttribution.turn(from: 1.0, to: 1.0, in: turns)?.speakerKey == "A", "so does an instant on the boundary")
        #expect(SpeakerAttribution.turn(from: 2.5, to: 2.6, in: turns)?.speakerKey == "B")
        #expect(SpeakerAttribution.turn(from: 0, to: 1, in: []) == nil)
    }

    @Test func overlappingSpeechGoesToTheVoiceThatCoversMoreOfTheWord() {
        let turns = [Diarization.Turn(speakerKey: "A", start: 0, end: 5), Diarization.Turn(speakerKey: "B", start: 2, end: 2.5)]

        #expect(SpeakerAttribution.turn(from: 2.2, to: 2.8, in: turns)?.speakerKey == "A")
        #expect(SpeakerAttribution.turn(from: 2.1, to: 2.4, in: turns)?.speakerKey == "A", "a tie goes to the earlier turn")
    }

    @Test func theWholeTrackIsDiarizedOnceSoSpeakersHoldAcrossChunks() async throws {
        let speech = SyntheticSpeech(wordCount: 160)
        let duration = speech.duration
        let turns = stride(from: 0.0, to: duration, by: 17).enumerated().map { index, start in
            (index.isMultiple(of: 2) ? "even" : "odd", start, min(start + 17, duration))
        }
        let diarizer = ScriptedDiarizer(turns)
        let transcriber = WordSampleTranscriber()

        let transcript = try await Finalizer(transcriber: transcriber, diarizer: diarizer)
            .finalize(tracks: [speech.track], language: .english, prior: Transcript(title: "", language: .english))

        #expect(transcriber.chunkLengths.count >= 4)
        #expect(diarizer.receivedLengths == [speech.track.samples.count])
        #expect(transcript.speakers.map(\.id) == [1, 2])
        for utterance in transcript.utterances {
            for word in utterance.words {
                let middle = (word.start + word.end) / 2
                #expect(utterance.speaker == (Int(middle / 17).isMultiple(of: 2) ? 1 : 2), "\(word.text) at \(middle) s")
            }
        }
    }

    @Test func withoutTurnsEverythingIsOneSpeakerWithoutEmbedding() async throws {
        let transcript = try await Self.finalize(Self.sixWords, ScriptedDiarizer([]))

        #expect(transcript.speakers == [Speaker(id: 1)])
        #expect(transcript.utterances.allSatisfy { $0.speaker == 1 })
    }

    @Test func eachTrackHasItsOwnSpeakers() async throws {
        let diarizer = ScriptedDiarizer([("A", 0, 10)], embeddings: ["A": [1]])

        let transcript = try await Finalizer(transcriber: WordSampleTranscriber(), diarizer: diarizer).finalize(
            tracks: [Self.sixWords.track, SyntheticSpeech(gaps: [2]).track],
            language: .english,
            prior: Transcript(title: "", language: .english)
        )

        #expect(transcript.speakers.map(\.id) == [1, 2])
        #expect(transcript.utterances.map(\.speaker) == [1, 2, 2])
        #expect(transcript.utterances.map(\.start) == transcript.utterances.map(\.start).sorted())
    }

    @Test func withoutWordTimesAChunkGoesToTheVoiceHeardMostInIt() async throws {
        let diarizer = ScriptedDiarizer([("A", 0, 1), ("B", 1, 4)], embeddings: ["A": [1], "B": [2]])

        let transcript = try await Self.finalize(Self.sixWords, diarizer, language: .japanese)

        #expect(transcript.utterances.count == 1)
        #expect(transcript.speakers == [Speaker(id: 1, embedding: [2])])
    }

    @Test func aSpeakerWithoutEmbeddingStillDecodesFromTheLibrary() throws {
        let speaker = try JSONDecoder().decode(Speaker.self, from: Data(#"{"id": 2, "label": "Ana"}"#.utf8))

        #expect(speaker == Speaker(id: 2, label: "Ana"))
    }
}

/// Returns the same turns for every track and records how much audio it was given.
final class ScriptedDiarizer: Diarizer {
    private let diarization: Diarization
    private let lengths = Mutex<[Int]>([])
    private let speakerCounts = Mutex<[Int?]>([])

    init(_ turns: [(String, TimeInterval, TimeInterval)], embeddings: [String: [Float]] = [:]) {
        diarization = Diarization(
            turns: turns.map { Diarization.Turn(speakerKey: $0.0, start: $0.1, end: $0.2) },
            embeddings: embeddings
        )
    }

    var receivedLengths: [Int] { lengths.withLock { $0 } }
    var receivedSpeakerCounts: [Int?] { speakerCounts.withLock { $0 } }

    func diarize(_ samples: [Float], speakerCount: Int?, progress: @escaping @Sendable (Double) -> Void) async throws -> Diarization {
        lengths.withLock { $0.append(samples.count) }
        speakerCounts.withLock { $0.append(speakerCount) }
        progress(1)
        return diarization
    }
}

/// Hears one voice over the whole track.
struct OneVoiceDiarizer: Diarizer {
    static let embedding: [Float] = [0.5, -0.5]

    func diarize(_ samples: [Float], speakerCount: Int?, progress: @escaping @Sendable (Double) -> Void) async throws -> Diarization {
        progress(1)
        let end = Double(samples.count) / AudioTrack.sampleRate
        return Diarization(turns: [.init(speakerKey: "voice", start: 0, end: end)], embeddings: ["voice": Self.embedding])
    }
}
