import Foundation
import Testing
@testable import EscribaCore

/// Voices in 2-D: Ana along x, Ben along y. A voice at angle θ from Ana is at cosine distance 1 − cos θ.
@Suite struct KnownVoicesTests {
    static let ana: [Float] = [1, 0]
    static let ben: [Float] = [0, 1]
    /// Cosine distance 0.02 from Ana.
    static let anaAgain: [Float] = [0.98, 0.199]
    /// Cosine distance 0.08 from Ana.
    static let anaFarther: [Float] = [0.92, 0.392]

    static func meeting(_ speakers: [Speaker], stage: Transcript.Stage = .finalized) -> Transcript {
        Transcript(
            title: "Meeting",
            language: .english,
            stage: stage,
            speakers: speakers,
            utterances: speakers.enumerated().map { index, speaker in
                Utterance(speaker: speaker.id, start: Double(index), end: Double(index) + 0.5, text: "w\(index)", words: [])
            }
        )
    }

    /// An earlier Transcript in which the user labeled Ana and Ben.
    static func labeled() throws -> Transcript {
        var transcript = meeting([Speaker(id: 1, embedding: ana), Speaker(id: 2, embedding: ben)])
        try transcript.rename(speaker: 1, label: "Ana")
        try transcript.rename(speaker: 2, label: "Ben")
        return transcript
    }

    @Test func labelingASpeakerMakesItsVoiceKnownAndRenamingOrClearingFollows() throws {
        var earlier = try Self.labeled()
        #expect(KnownVoice.all(in: [earlier]).map(\.label) == ["Ana", "Ben"])

        try earlier.rename(speaker: 1, label: "Ana María")
        try earlier.rename(speaker: 2, label: "")

        let voices = KnownVoice.all(in: [earlier])
        #expect(voices.map(\.label) == ["Ana María"])
        #expect(voices[0].samples == [KnownVoice.Sample(transcript: earlier.id, embedding: Self.ana)])
    }

    @Test func aVoiceLabeledInSeveralTranscriptsIsOneKnownVoice() throws {
        var other = Self.meeting([Speaker(id: 1, embedding: Self.anaAgain)])
        try other.rename(speaker: 1, label: "Ana")

        let ana = try #require(KnownVoice.all(in: [try Self.labeled(), other]).first { $0.label == "Ana" })

        #expect(ana.samples.map(\.embedding) == [Self.ana, Self.anaAgain])
        #expect(ana.transcriptCount == 2)
    }

    @Test func aMergedSpeakersVoiceJoinsTheSurvivorsAndReassignChangesNothing() throws {
        var earlier = Self.meeting([
            Speaker(id: 1, embedding: Self.ana),
            Speaker(id: 2, embedding: Self.ben),
            Speaker(id: 3, embedding: Self.anaFarther),
        ])
        try earlier.rename(speaker: 1, label: "Ana")
        try earlier.merge(3, into: 1)
        let merged = KnownVoice.all(in: [earlier])

        try earlier.reassign(utterance: 1, to: 1)

        #expect(merged.map(\.label) == ["Ana"])
        #expect(merged[0].samples.map(\.embedding) == [Self.ana, Self.anaFarther])
        #expect(KnownVoice.all(in: [earlier]) == merged)
    }

    @Test func suggestionsMeDraftsAndForgottenVoicesAreNotKnown() throws {
        var session = Self.meeting([
            Speaker(id: 1, label: "Emanuel", embedding: Self.ben, role: .me),
            Speaker(id: 2, label: "Ana", isLabelSuggested: true, embedding: Self.ana),
            Speaker(id: 3, label: "Ben", isVoiceForgotten: true, embedding: Self.ben),
        ])
        let draft = Self.meeting([Speaker(id: 1, label: "Ana", embedding: Self.ana)], stage: .draft)
        #expect(KnownVoice.all(in: [session, draft]).isEmpty)

        try session.acceptSuggestedLabel(speaker: 2)
        #expect(KnownVoice.all(in: [session, draft]).map(\.label) == ["Ana"])
    }

    @Test func aSpeakerWithinTheThresholdOfAKnownVoiceGetsItsLabelAsASuggestion() throws {
        let known = KnownVoice.all(in: [try Self.labeled()])
        let new = Self.meeting([Speaker(id: 1, embedding: Self.anaAgain), Speaker(id: 2, embedding: [-1, -1])])

        let suggested = new.suggestingLabels(from: known, threshold: 0.1)

        #expect(suggested.speaker(1) == Speaker(id: 1, label: "Ana", isLabelSuggested: true, embedding: Self.anaAgain))
        #expect(suggested.speaker(2)?.label == nil)
        #expect(suggested.utterances == new.utterances)
    }

    @Test func noSpeakerBeyondTheThresholdGetsASuggestion() throws {
        let known = KnownVoice.all(in: [try Self.labeled()])
        let new = Self.meeting([Speaker(id: 1, embedding: Self.anaFarther)])

        #expect(new.suggestingLabels(from: known, threshold: 0.05) == new)
        #expect(new.suggestingLabels(from: known, threshold: 0.1).speaker(1)?.label == "Ana")
    }

    @Test func twoSpeakersNeverGetTheSameLabelAndTheCloserOneWins() throws {
        let known = KnownVoice.all(in: [try Self.labeled()])
        let new = Self.meeting([Speaker(id: 1, embedding: Self.anaFarther), Speaker(id: 2, embedding: Self.anaAgain)])

        let suggested = new.suggestingLabels(from: known, threshold: 0.1)

        #expect(suggested.speakers.map(\.label) == [nil, "Ana"])
    }

    @Test func aLabelAlreadyInTheTranscriptIsNotSuggestedAgain() throws {
        let known = KnownVoice.all(in: [try Self.labeled()])
        var new = Self.meeting([Speaker(id: 1, embedding: Self.ben), Speaker(id: 2, embedding: Self.anaAgain)])
        try new.rename(speaker: 1, label: "Ana")

        #expect(new.suggestingLabels(from: known, threshold: 0.1) == new)
    }

    @Test func meIsNeverMatched() throws {
        let known = KnownVoice.all(in: [try Self.labeled()])
        let session = Self.meeting([Speaker(id: 1, embedding: Self.ana, role: .me)])

        #expect(session.suggestingLabels(from: known, threshold: 0.1) == session)
    }

    @Test func aTranscriptsOwnLabeledSpeakersAreNotEvidenceForItsOthers() throws {
        var transcript = Self.meeting([Speaker(id: 1, embedding: Self.ana), Speaker(id: 2, embedding: Self.anaAgain)])
        try transcript.rename(speaker: 1, label: "Ana María")

        #expect(transcript.suggestingLabels(from: KnownVoice.all(in: [transcript]), threshold: 0.1) == transcript)
    }

    @Test func aDraftGetsNoSuggestions() throws {
        let draft = Self.meeting([Speaker(id: 1, embedding: Self.ana)], stage: .draft)

        #expect(draft.suggestingLabels(from: KnownVoice.all(in: [try Self.labeled()]), threshold: 0.1) == draft)
    }

    @Test func aRejectedSuggestionIsNotOfferedAgainForThatSpeaker() throws {
        let known = KnownVoice.all(in: [try Self.labeled()])
        var suggested = Self.meeting([Speaker(id: 1, embedding: Self.anaAgain)]).suggestingLabels(from: known, threshold: 0.1)

        try suggested.rejectSuggestedLabel(speaker: 1)

        #expect(suggested.speaker(1)?.label == nil)
        #expect(suggested.speaker(1)?.rejectedLabels == ["Ana"])
        #expect(suggested.suggestingLabels(from: known, threshold: 0.1) == suggested)
    }

    @Test func changingASuggestionRejectsItAndAcceptingKeepsIt() throws {
        let known = KnownVoice.all(in: [try Self.labeled()])
        let suggested = Self.meeting([Speaker(id: 1, embedding: Self.anaAgain)]).suggestingLabels(from: known, threshold: 0.1)

        var changed = suggested
        try changed.rename(speaker: 1, label: "Carla")
        var accepted = suggested
        try accepted.acceptSuggestedLabel(speaker: 1)

        #expect(changed.speaker(1) == Speaker(id: 1, label: "Carla", rejectedLabels: ["Ana"], embedding: Self.anaAgain))
        #expect(accepted.speaker(1) == Speaker(id: 1, label: "Ana", embedding: Self.anaAgain))
    }

    /// A Transcript from `day` in which the user labeled one Speaker, Ana's voice.
    static func labeled(_ label: String, day: Double, embedding: [Float] = ana) throws -> Transcript {
        var transcript = Transcript(
            title: "Day \(day)", createdAt: Date(timeIntervalSince1970: day * 86_400), language: .english, stage: .finalized,
            speakers: [Speaker(id: 1, embedding: embedding)]
        )
        try transcript.rename(speaker: 1, label: label)
        return transcript
    }

    @Test func labelsDifferingOnlyInCaseAreOneVoiceNamedAsMostRecentlyLabeled() throws {
        let older = try Self.labeled("Ana", day: 1)
        let newer = try Self.labeled("ana", day: 2, embedding: Self.anaAgain)

        for library in [[older, newer], [newer, older]] {
            let voices = KnownVoice.all(in: library)
            #expect(voices.map(\.label) == ["ana"])
            #expect(voices[0].transcriptCount == 2)
        }
    }

    @Test func aLabelInAnyCaseIsTakenRejectedAndForgottenAsOne() throws {
        let known = KnownVoice.all(in: [try Self.labeled("ana", day: 1)])

        var taken = Self.meeting([Speaker(id: 1, embedding: Self.ben), Speaker(id: 2, embedding: Self.anaAgain)])
        try taken.rename(speaker: 1, label: "ANA")
        let rejected = Self.meeting([Speaker(id: 1, rejectedLabels: ["Ana"], embedding: Self.anaAgain)])
        var forgotten = try Self.labeled("ana", day: 1)
        forgotten.forgetVoices(["Ana"])

        #expect(taken.suggestingLabels(from: known, threshold: 0.1) == taken)
        #expect(rejected.suggestingLabels(from: known, threshold: 0.1) == rejected)
        #expect(KnownVoice.all(in: [forgotten]).isEmpty)
    }

    @Test func typingALabelInAnotherCaseRejectsTheSameSuggestionElsewhere() throws {
        let known = KnownVoice.all(in: [try Self.labeled("Ana", day: 1)])
        var transcript = Self.meeting([Speaker(id: 1, embedding: [-1, -1]), Speaker(id: 2, embedding: Self.anaAgain)])
            .suggestingLabels(from: known, threshold: 0.1)

        try transcript.rename(speaker: 1, label: "ana")

        #expect(transcript.speakers.map(\.label) == ["ana", nil])
    }

    @Test func givingASuggestedLabelToAnotherSpeakerRejectsTheSuggestion() throws {
        let known = KnownVoice.all(in: [try Self.labeled()])
        var transcript = Self.meeting([Speaker(id: 1, embedding: [-1, -1]), Speaker(id: 2, embedding: Self.anaAgain)])
            .suggestingLabels(from: known, threshold: 0.1)
        #expect(transcript.speakers.map(\.label) == [nil, "Ana"])

        try transcript.rename(speaker: 1, label: "Ana")

        #expect(transcript.speaker(2) == Speaker(id: 2, rejectedLabels: ["Ana"], embedding: Self.anaAgain))
        #expect(transcript.speakers.map(\.label) == ["Ana", nil])
    }

    @Test func savingAForgottenSpeakersLabelUnchangedKeepsItForgotten() throws {
        var earlier = try Self.labeled()
        earlier.forgetVoices(["Ana"])

        try earlier.rename(speaker: 1, label: "Ana ")

        #expect(earlier.speaker(1)?.isVoiceForgotten == true)
    }

    @Test func forgettingAVoiceKeepsItsLabelsWithdrawsItsSuggestionsAndLabelingAgainMakesItKnown() throws {
        var earlier = try Self.labeled()
        var suggested = Self.meeting([Speaker(id: 1, embedding: Self.anaAgain)])
            .suggestingLabels(from: KnownVoice.all(in: [earlier]), threshold: 0.1)

        earlier.forgetVoices(["Ana"])
        suggested.forgetVoices(["Ana"])

        #expect(earlier.speaker(1)?.name == "Ana")
        #expect(suggested.speaker(1) == Speaker(id: 1, embedding: Self.anaAgain))
        #expect(KnownVoice.all(in: [earlier, suggested]).map(\.label) == ["Ben"])

        try earlier.rename(speaker: 1, label: "")
        try earlier.rename(speaker: 1, label: "Ana")
        #expect(KnownVoice.all(in: [earlier]).map(\.label) == ["Ana", "Ben"])
    }

    @Test func reFinalizeCarriesSuggestionsAndRejectionsWithoutReportingASuggestionLost() async throws {
        var prior = try await RefinalizeTests.finalize(RefinalizeTests.anaThenBen())
        prior = prior.suggestingLabels(from: KnownVoice.all(in: [try Self.labeled()]), threshold: 0.1)
        try prior.rejectSuggestedLabel(speaker: 2)
        #expect(prior.speakers.map(\.label) == ["Ana", nil])

        let carried = try await RefinalizeTests.refinalize(prior, RefinalizeTests.anaThenBen())
        let lost = try await RefinalizeTests.refinalize(prior, RefinalizeTests.anaThenBen(ana: [-1, 0], ben: [0, -1]))

        #expect(carried.lost.isEmpty)
        #expect(carried.transcript == prior)
        #expect(lost.lost.isEmpty)
    }

    @Test func storedSuggestionsRejectionsAndForgottenVoicesSurviveEncoding() throws {
        let speaker = Speaker(id: 2, label: "Ana", isLabelSuggested: true, rejectedLabels: ["Ben"], isVoiceForgotten: true, embedding: [1, 0])

        #expect(try JSONDecoder().decode(Speaker.self, from: JSONEncoder().encode(speaker)) == speaker)
        #expect(try JSONDecoder().decode(Speaker.self, from: Data(#"{"id":1,"label":"Ana"}"#.utf8)) == Speaker(id: 1, label: "Ana"))
    }

    @MainActor @Test func theLibraryForgetsVoicesInEveryTranscript() throws {
        let storeURL = URL.temporaryDirectory.appending(path: "EscribaCoreTests-\(UUID().uuidString)/Library.store")
        let library = try Library(storeURL: storeURL)
        try library.save(try Self.labeled())
        var other = Self.meeting([Speaker(id: 1, embedding: Self.anaAgain)])
        try other.rename(speaker: 1, label: "Ana")
        try library.save(other)

        try library.forgetVoices(["Ana"])
        try library.forgetVoices(["Ana"])

        #expect(KnownVoice.all(in: try library.transcripts()).map(\.label) == ["Ben"])
        #expect(try library.transcripts().allSatisfy { $0.speaker(1)?.label == "Ana" })
    }
}
