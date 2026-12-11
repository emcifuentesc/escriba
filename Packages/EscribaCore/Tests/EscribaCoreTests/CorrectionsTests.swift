import Foundation
import Testing
@testable import EscribaCore

@Suite struct CorrectionsTests {
    static func transcript(stage: Transcript.Stage = .finalized) -> Transcript {
        Transcript(
            title: "Standup",
            language: .english,
            stage: stage,
            speakers: [
                Speaker(id: 1, embedding: [1, 0]),
                Speaker(id: 2, embedding: [0, 1]),
                Speaker(id: 3, embedding: [1, 1]),
            ],
            utterances: [
                Utterance(speaker: 1, start: 0, end: 1, text: "Good morning", words: [
                    TimedWord(text: "Good", start: 0, end: 0.4),
                    TimedWord(text: "morning", start: 0.5, end: 1),
                ]),
                Utterance(speaker: 2, start: 1.5, end: 2, text: "Hi", words: [TimedWord(text: "Hi", start: 1.5, end: 2)]),
                Utterance(speaker: 3, start: 2.5, end: 3, text: "Hello", words: [TimedWord(text: "Hello", start: 2.5, end: 3)]),
                Utterance(speaker: 1, start: 3.5, end: 4, text: "Let's start", words: []),
            ]
        )
    }

    @Test func renameSetsATrimmedSpeakerLabelAndABlankOneClearsIt() throws {
        var transcript = Self.transcript()

        try transcript.rename(speaker: 2, label: "  Ana ")
        #expect(transcript.speaker(2)?.name == "Ana")

        try transcript.rename(speaker: 2, label: " ")
        #expect(transcript.speaker(2)?.label == nil)
        #expect(transcript.speaker(2)?.name == "Speaker 2")
        #expect(transcript.corrections.isEmpty)
    }

    @Test func labelingMeKeepsItMeAndClearingTheLabelNamesItMeAgain() throws {
        var session = Self.transcript()
        session.speakers.append(Speaker(id: 4, role: .me))
        #expect(session.speaker(4)?.name == "Me")

        try session.rename(speaker: 4, label: "Emanuel")
        #expect(session.speaker(4) == Speaker(id: 4, label: "Emanuel", role: .me))

        try session.rename(speaker: 4, label: "")
        #expect(session.speaker(4)?.name == "Me")
    }

    @Test func meNeverMergesWithTheSourceAppsSpeakersButItsUtterancesCanBeReassigned() throws {
        var session = Self.transcript()
        session.speakers.append(Speaker(id: 4, role: .me))

        #expect(throws: CorrectionError.mergingMe) { try session.merge(4, into: 1) }
        #expect(throws: CorrectionError.mergingMe) { try session.merge(1, into: 4) }

        try session.reassign(utterance: 0, to: 4)
        #expect(session.utterances[0].speaker == 4)
    }

    @Test func aDraftTranscriptRejectsEveryCorrection() {
        var draft = Self.transcript(stage: .draft)
        let before = draft

        #expect(throws: CorrectionError.draft) { try draft.rename(speaker: 1, label: "Ana") }
        #expect(throws: CorrectionError.draft) { try draft.merge(3, into: 2) }
        #expect(throws: CorrectionError.draft) { try draft.reassign(utterance: 1, to: 1) }
        #expect(throws: CorrectionError.draft) { try draft.editText(utterance: 0, text: "Morning") }
        #expect(draft == before)
    }

    @Test func correctionsOfThingsThatDontExistAreRejected() {
        var transcript = Self.transcript()
        let before = transcript

        #expect(throws: CorrectionError.unknownSpeaker(9)) { try transcript.rename(speaker: 9, label: "Ana") }
        #expect(throws: CorrectionError.unknownSpeaker(9)) { try transcript.merge(9, into: 1) }
        #expect(throws: CorrectionError.unknownSpeaker(9)) { try transcript.merge(1, into: 9) }
        #expect(throws: CorrectionError.sameSpeaker) { try transcript.merge(1, into: 1) }
        #expect(throws: CorrectionError.unknownUtterance(4)) { try transcript.reassign(utterance: 4, to: 1) }
        #expect(throws: CorrectionError.unknownSpeaker(9)) { try transcript.reassign(utterance: 0, to: 9) }
        #expect(throws: CorrectionError.unknownUtterance(-1)) { try transcript.editText(utterance: -1, text: "Hi") }
        #expect(throws: CorrectionError.emptyText) { try transcript.editText(utterance: 0, text: " \n") }
        #expect(transcript == before)
    }

    @Test func mergeMovesEveryUtteranceAndKeepsTheSurvivorsLabelAndEmbedding() throws {
        var transcript = Self.transcript()
        try transcript.rename(speaker: 2, label: "Ana")
        try transcript.rename(speaker: 3, label: "Ana's echo")

        try transcript.merge(3, into: 2)

        #expect(transcript.speakers == [Speaker(id: 1, embedding: [1, 0]), Speaker(id: 2, label: "Ana", embedding: [0, 1])])
        #expect(transcript.utterances.map(\.speaker) == [1, 2, 2, 1])
        #expect(transcript.utterances.map(\.text) == ["Good morning", "Hi", "Hello", "Let's start"])
        #expect(transcript.corrections.merges == [
            Corrections.Merge(speaker: Speaker(id: 3, label: "Ana's echo", embedding: [1, 1]), into: 2),
        ])
    }

    @Test func mergingTheSurvivorAgainKeepsEveryRecordPointingAtASpeakerThatExists() throws {
        var transcript = Self.transcript()
        try transcript.merge(3, into: 2)
        try transcript.reassign(utterance: 0, to: 2)

        try transcript.merge(2, into: 1)

        #expect(transcript.speakers.map(\.id) == [1])
        #expect(transcript.corrections.merges.map(\.speaker.id) == [3, 2])
        #expect(transcript.corrections.merges.map(\.into) == [1, 1])
        #expect(transcript.corrections.reassignments.map(\.speaker) == [1])
    }

    @Test func reassignMovesOneUtteranceAndRecordsItsTimeRange() throws {
        var transcript = Self.transcript()

        try transcript.reassign(utterance: 1, to: 1)
        try transcript.reassign(utterance: 1, to: 3)

        #expect(transcript.utterances.map(\.speaker) == [1, 3, 3, 1])
        #expect(transcript.corrections.reassignments == [Corrections.Reassignment(start: 1.5, end: 2, speaker: 3)])
    }

    @Test func editTextKeepsTheTimeRangeDropsWordTimesAndRecordsTheEdit() throws {
        var transcript = Self.transcript()

        try transcript.editText(utterance: 0, text: "Good morning, everyone")
        try transcript.editText(utterance: 0, text: " Good morning, everybody ")

        let edited = transcript.utterances[0]
        #expect(edited.text == "Good morning, everybody")
        #expect(edited.words.isEmpty)
        #expect((edited.start, edited.end) == (0, 1))
        #expect(transcript.hasEditedText(utterance: 0))
        #expect(!transcript.hasEditedText(utterance: 1))
        #expect(transcript.corrections.textEdits == [Corrections.TextEdit(start: 0, end: 1, text: "Good morning, everybody")])
    }

    @Test func exportsUseLabelsAndEditedText() throws {
        var transcript = Self.transcript()
        try transcript.rename(speaker: 1, label: "Ana")
        try transcript.merge(3, into: 2)
        try transcript.editText(utterance: 2, text: "Hello all")

        let markdown = Exporter.export(transcript, format: .markdown)
        let srt = Exporter.export(transcript, format: .srt)

        #expect(markdown.contains("**Ana** [00:00:00]\nGood morning"))
        #expect(markdown.contains("**Speaker 2** [00:00:02]\nHello all"))
        #expect(!markdown.contains("Speaker 3"))
        #expect(srt.contains("00:00:02,500 --> 00:00:03,000\nSpeaker 2: Hello all"))
    }

    @MainActor @Test func correctionsSurviveTheLibrary() throws {
        var transcript = Self.transcript()
        try transcript.rename(speaker: 1, label: "Ana")
        try transcript.merge(3, into: 2)
        try transcript.reassign(utterance: 3, to: 2)
        try transcript.editText(utterance: 0, text: "Morning")

        let library = try Library(storeURL: URL.temporaryDirectory.appending(path: "EscribaCoreTests-\(UUID().uuidString)/Library.store"))
        try library.save(transcript)

        #expect(try library.transcripts() == [transcript])
    }
}
