import Foundation
import Testing
@testable import EscribaCore

/// Six words, w0 at 0.5–0.9 s … w5 at 3.5–3.9 s (`DiarizationTests.sixWords`), and two voices taking three each.
@Suite struct RefinalizeTests {
    static let speech = DiarizationTests.sixWords
    static let ana: [Float] = [1, 0]
    static let ben: [Float] = [0, 1]

    /// Ana speaks first, so she is Speaker 1: "w0 w1 w2" is Ana's, "w3 w4 w5" Ben's.
    static func anaThenBen(ana: [Float] = Self.ana, ben: [Float] = Self.ben) -> ScriptedDiarizer {
        ScriptedDiarizer([("a", 0.4, 2.2), ("b", 2.2, 4.0)], embeddings: ["a": ana, "b": ben])
    }

    static func finalize(_ diarizer: any Diarizer, language: Language = .english) async throws -> Transcript {
        try await DiarizationTests.finalize(speech, diarizer, language: language)
    }

    /// Finalizes the recording again, as the Queue does, then carries `prior`'s corrections over, as delivery does.
    static func refinalize(
        _ prior: Transcript,
        _ diarizer: any Diarizer,
        tracks: [AudioTrack] = [speech.track],
        language: Language = .english
    ) async throws -> Refinalization {
        let fresh = try await Finalizer(transcriber: WordSampleTranscriber(), diarizer: diarizer)
            .finalize(tracks: tracks, language: language, prior: prior)
        return Refinalization(carryingOver: prior, to: fresh)
    }

    @Test func theSameSpeakersKeepTheirLabels() async throws {
        var prior = try await Self.finalize(Self.anaThenBen())
        try prior.rename(speaker: 1, label: "Ana")
        try prior.rename(speaker: 2, label: "Ben")

        let result = try await Self.refinalize(prior, Self.anaThenBen())

        #expect(result.lost.isEmpty)
        #expect(result.transcript == prior)
    }

    @Test func renumberedSpeakersTakeTheLabelOfTheVoiceTheySoundLike() async throws {
        var prior = try await Self.finalize(Self.anaThenBen())
        try prior.rename(speaker: 1, label: "Ana")
        try prior.rename(speaker: 2, label: "Ben")
        // Diarization now hears Ben first, and measures both voices slightly differently.
        let benThenAna = ScriptedDiarizer([("x", 0.4, 2.2), ("y", 2.2, 4.0)], embeddings: ["x": [0.1, 1], "y": [1, -0.2]])

        let result = try await Self.refinalize(prior, benThenAna)

        #expect(result.lost.isEmpty)
        #expect(result.transcript.speakers.map(\.name) == ["Ben", "Ana"])
        #expect(result.transcript.utterances.map(\.text) == ["w0 w1 w2", "w3 w4 w5"])
    }

    @Test func aLabelWithNoSimilarVoiceIsReportedLostAndNotGuessed() async throws {
        var prior = try await Self.finalize(Self.anaThenBen())
        try prior.rename(speaker: 1, label: "Ana")
        try prior.rename(speaker: 2, label: "Ben")

        let result = try await Self.refinalize(prior, Self.anaThenBen(ana: [-1, 0.2]))

        #expect(result.lost == [.label("Ana")])
        #expect(result.transcript.speakers.map(\.name) == ["Speaker 1", "Ben"])
    }

    @Test func aMergedVoiceIsMergedAgainUnderTheSurvivorsLabel() async throws {
        let threeVoices = ScriptedDiarizer(
            [("a", 0.4, 1.6), ("b", 1.6, 2.8), ("a2", 2.8, 4.0)],
            embeddings: ["a": [1, 0], "b": [0, 1], "a2": [0.6, 0.8]]
        )
        var prior = try await Self.finalize(threeVoices)
        #expect(prior.utterances.map(\.speaker) == [1, 2, 3])
        try prior.merge(3, into: 1)
        try prior.rename(speaker: 1, label: "Ana")

        let result = try await Self.refinalize(prior, threeVoices)

        #expect(result.lost.isEmpty)
        #expect(result.transcript.speakers.map(\.name) == ["Ana", "Speaker 2"])
        #expect(result.transcript.utterances.map(\.speaker) == [1, 2, 1])
        #expect(result.transcript.corrections.merges.map(\.speaker.id) == [3])
    }

    @Test func aMergedVoiceThatIsNoLongerHeardIsReportedLost() async throws {
        let threeVoices = ScriptedDiarizer(
            [("a", 0.4, 1.6), ("b", 1.6, 2.8), ("a2", 2.8, 4.0)],
            embeddings: ["a": [1, 0], "b": [0, 1], "a2": [0.6, 0.8]]
        )
        var prior = try await Self.finalize(threeVoices)
        try prior.merge(3, into: 1)
        let different = ScriptedDiarizer(
            [("a", 0.4, 1.6), ("b", 1.6, 2.8), ("c", 2.8, 4.0)],
            embeddings: ["a": [1, 0], "b": [0, 1], "c": [-1, -1]]
        )

        let result = try await Self.refinalize(prior, different)

        #expect(result.lost == [.merge(speaker: "Speaker 3", into: "Speaker 1")])
        #expect(result.transcript.speakers.count == 3)
    }

    @Test func reassignmentsAndTextEditsFollowTheirTimeRangeToTheNewSpeakers() async throws {
        var prior = try await Self.finalize(Self.anaThenBen())
        try prior.rename(speaker: 1, label: "Ana")
        try prior.reassign(utterance: 1, to: 1)
        try prior.editText(utterance: 0, text: "Hello, everyone")
        let benThenAna = ScriptedDiarizer([("x", 0.4, 2.2), ("y", 2.2, 4.0)], embeddings: ["x": Self.ben, "y": Self.ana])

        let result = try await Self.refinalize(prior, benThenAna)

        #expect(result.lost.isEmpty)
        let transcript = result.transcript
        #expect(transcript.speakers.map(\.name) == ["Speaker 1", "Ana"])
        #expect(transcript.utterances.map(\.speaker) == [1, 2])
        #expect(transcript.utterances.map(\.text) == ["Hello, everyone", "w3 w4 w5"])
        #expect(transcript.utterances[0].words.isEmpty)
        #expect(transcript.hasEditedText(utterance: 0))

        let again = try await Self.refinalize(transcript, Self.anaThenBen())
        #expect(again.lost.isEmpty)
        #expect(again.transcript.utterances.map(\.speaker) == [1, 1])
        #expect(again.transcript.utterances.map(\.text) == ["Hello, everyone", "w3 w4 w5"])
    }

    @Test func textEditsAreReportedLostWhenTheLanguageChanges() async throws {
        var prior = try await Self.finalize(Self.anaThenBen())
        try prior.rename(speaker: 2, label: "Ben")
        try prior.editText(utterance: 0, text: "Hello, everyone")

        let result = try await Self.refinalize(prior, Self.anaThenBen(), language: .spanish)

        #expect(result.lost == [.textEdit(at: prior.utterances[0].start, text: "Hello, everyone")])
        #expect(result.transcript.language == .spanish)
        #expect(result.transcript.utterances.map(\.text) == ["w0 w1 w2", "w3 w4 w5"])
        #expect(result.transcript.speakers.map(\.name) == ["Speaker 1", "Ben"])
    }

    @Test func correctionsWhoseUtterancesNoLongerLineUpAreReportedLost() throws {
        var prior = Transcript(
            title: "", language: .english, stage: .finalized,
            speakers: [Speaker(id: 1, embedding: Self.ana), Speaker(id: 2, embedding: Self.ben)],
            utterances: [
                Utterance(speaker: 1, start: 0, end: 1, text: "one", words: []),
                Utterance(speaker: 1, start: 1, end: 3, text: "two", words: []),
                Utterance(speaker: 2, start: 3, end: 8, text: "three", words: []),
            ]
        )
        try prior.reassign(utterance: 0, to: 2)
        try prior.editText(utterance: 2, text: "THREE")
        // The new pass hears one long Utterance where the first two were, and splits the third in two.
        let fresh = Transcript(
            title: "", language: .english, stage: .finalized,
            speakers: [Speaker(id: 1, embedding: Self.ana), Speaker(id: 2, embedding: Self.ben)],
            utterances: [
                Utterance(speaker: 1, start: 0, end: 3, text: "one two", words: []),
                Utterance(speaker: 2, start: 3, end: 5, text: "thr", words: []),
                Utterance(speaker: 2, start: 5, end: 8, text: "ee", words: []),
            ]
        )

        let result = CarryOver.apply(prior, to: fresh)

        #expect(result.lost == [
            .reassignment(at: 0, to: "Speaker 2"),
            .textEdit(at: 3, text: "THREE"),
        ])
        #expect(result.transcript == fresh)
    }

    @Test func meKeepsItsLabelByRoleThoughItHasNoVoiceEmbedding() async throws {
        let tracks = [MeAttributionTests.microphone, MeAttributionTests.sourceApp]
        var prior = try await Finalizer(transcriber: WordSampleTranscriber(), diarizer: Self.anaThenBen())
            .finalize(tracks: tracks, language: .english, prior: Transcript(title: "", language: .english))
        let me = try #require(prior.speakers.first { $0.role == .me })
        #expect(me.embedding == nil)
        try prior.rename(speaker: me.id, label: "Emanuel")
        let ana = try #require(prior.speakers.first { $0.embedding == Self.ana })
        try prior.rename(speaker: ana.id, label: "Ana")

        let result = try await Self.refinalize(prior, Self.anaThenBen(), tracks: tracks)

        #expect(result.lost.isEmpty)
        #expect(result.transcript.speakers.filter { $0.role == .me }.map(\.name) == ["Emanuel"])
        #expect(result.transcript == prior)
    }

    @Test func lostCorrectionsDescribeThemselvesForTheWarning() {
        #expect(LostCorrection.label("Ana").description == "Speaker Label “Ana”")
        #expect(LostCorrection.merge(speaker: "Speaker 3", into: "Ana").description == "Speaker 3 merged into Ana")
        #expect(LostCorrection.reassignment(at: 83, to: "Ana").description == "Utterance at 1:23 reassigned to Ana")
        #expect(LostCorrection.textEdit(at: 5, text: "Hi").description == "Text edit at 0:05: “Hi”")
    }
}
