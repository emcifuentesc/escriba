import Foundation
import Testing
@testable import EscribaCore

@MainActor @Suite struct LibraryTests {
    let storeURL = URL.temporaryDirectory.appending(path: "EscribaCoreTests-\(UUID().uuidString)/Library.store")

    static func transcript(title: String, createdAt: Date) -> Transcript {
        Transcript(
            title: title,
            createdAt: createdAt,
            language: .spanish,
            stage: .finalized,
            speakers: [Speaker(id: 1, embedding: [0.25, -1, 3.5])],
            utterances: [
                Utterance(speaker: 1, start: 0.5, end: 1.2, text: "Hola a todos.", words: [
                    TimedWord(text: "Hola", start: 0.5, end: 0.7),
                    TimedWord(text: "a", start: 0.75, end: 0.8),
                    TimedWord(text: "todos.", start: 0.85, end: 1.2),
                ]),
            ],
            originalFileBookmark: Data([9, 8, 7]),
            speakerCount: 2
        )
    }

    @Test func transcriptsSurviveReopeningTheStoreNewestFirst() throws {
        let older = Self.transcript(title: "Monday", createdAt: Date(timeIntervalSince1970: 1_000))
        let newer = Self.transcript(title: "Tuesday", createdAt: Date(timeIntervalSince1970: 2_000))
        do {
            let library = try Library(storeURL: storeURL)
            try library.save(older)
            try library.save(newer)
        }

        let reopened = try Library(storeURL: storeURL)

        #expect(try reopened.transcripts() == [newer, older])
    }

    @Test func savingAgainReplacesTheStoredTranscript() throws {
        let library = try Library(storeURL: storeURL)
        var transcript = Self.transcript(title: "Draft", createdAt: .now)
        try library.save(transcript)

        transcript.title = "Weekly sync"
        try transcript.rename(speaker: 1, label: "Ana")
        try transcript.editText(utterance: 0, text: "Hola a todas.")
        try library.save(transcript)

        #expect(try library.transcripts() == [transcript])
    }

    @Test func aReFinalizeInAnotherLanguageReplacesTheLanguageToo() throws {
        let library = try Library(storeURL: storeURL)
        let transcript = Self.transcript(title: "Call", createdAt: .now)
        try library.save(transcript)
        let refinalized = Transcript(id: transcript.id, title: transcript.title, createdAt: transcript.createdAt,
                                     language: .english, stage: .finalized, originalFileBookmark: transcript.originalFileBookmark)

        try library.save(refinalized)

        #expect(try library.transcripts() == [refinalized])
    }

    @Test func transcriptsStoredBeforeCorrectionsExistedLoadAsFinalizedWithoutCorrections() throws {
        let record = try TranscriptRecord(Self.transcript(title: "Old", createdAt: .now))
        record.content = Data(#"{"speakers": [{"id": 1}], "utterances": []}"#.utf8)

        let transcript = try record.transcript()

        #expect(transcript.stage == .finalized)
        #expect(transcript.corrections == Corrections())
        #expect(transcript.speakers == [Speaker(id: 1)])
    }

    @Test func liveSessionsStoredBeforeSpeakerRolesGetMeBackFromItsOldLabel() throws {
        let tracks = [LibraryTrack(role: .me, fileName: "Microphone.caf"), LibraryTrack(role: .diarized, fileName: "Zoom.caf")]
        let record = try TranscriptRecord(Transcript(title: "Old call", language: .english, libraryTracks: tracks))
        record.content = Data(#"{"speakers": [{"id": 1, "label": "Me"}, {"id": 2, "label": "Me", "embedding": [1]}], "utterances": []}"#.utf8)

        let transcript = try record.transcript()

        #expect(transcript.stage == .finalized)
        #expect(transcript.speakers == [Speaker(id: 1, role: .me), Speaker(id: 2, label: "Me", embedding: [1])])
    }

    @Test func aLiveSessionStoredBeforeStagesAndNeverFinalizedIsADraft() throws {
        let tracks = [LibraryTrack(role: .me, fileName: "Microphone.caf")]
        let record = try TranscriptRecord(Transcript(title: "Interrupted", language: .english, libraryTracks: tracks))
        record.content = Data(#"{"speakers": [], "utterances": []}"#.utf8)

        #expect(try record.transcript().stage == .draft)
    }

    @Test func deleteRemovesOnlyThatTranscript() throws {
        let library = try Library(storeURL: storeURL)
        let keep = Self.transcript(title: "Keep", createdAt: .now)
        let drop = Self.transcript(title: "Drop", createdAt: .now)
        try library.save(keep)
        try library.save(drop)

        try library.delete(drop.id)
        try library.delete(drop.id)

        #expect(try library.transcripts() == [keep])
    }

    @Test func aRenameIsTrimmedAndSurvivesReopeningTheStore() throws {
        var transcript = Self.transcript(title: "meeting.m4a", createdAt: .now)
        transcript.speakers[0].label = "Ana"
        do {
            let library = try Library(storeURL: storeURL)
            try library.save(transcript)
            #expect(try library.rename(transcript.id, to: "  Reunión con Ana \n") == "Reunión con Ana")
        }

        let reopened = try Library(storeURL: storeURL)

        transcript.title = "Reunión con Ana"
        #expect(try reopened.transcripts() == [transcript])
    }

    @Test func aBlankRenameOrAnUnknownTranscriptChangesNothing() throws {
        let library = try Library(storeURL: storeURL)
        let transcript = Self.transcript(title: "Weekly sync", createdAt: .now)
        try library.save(transcript)

        #expect(try library.rename(transcript.id, to: "   ") == nil)
        #expect(try library.rename(UUID(), to: "Ghost") == nil)

        #expect(try library.transcripts() == [transcript])
    }

    @Test func deletingAFileTranscriptionNeverTouchesItsOriginalFile() throws {
        let original = storeURL.deletingLastPathComponent().appending(path: "meeting.m4a")
        try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: original)
        let library = try Library(storeURL: storeURL)
        let transcript = Transcript(title: "Meeting", language: .spanish, originalFileBookmark: try OriginalFile.bookmark(original))
        try library.save(transcript)

        try library.delete(transcript.id)

        #expect(try library.transcripts().isEmpty)
        #expect(try Data(contentsOf: original) == Data("audio".utf8))
    }

    @Test func deletingALiveSessionWhoseAudioIsAlreadyGoneSucceeds() throws {
        let library = try Library(storeURL: storeURL)
        let session = Transcript(title: "Weekly sync", language: .english, libraryTracks: [LibraryTrack(role: .me, fileName: "Microphone.caf")])
        try library.save(session)

        try library.delete(session.id)

        #expect(try library.transcripts().isEmpty)
    }

    @Test func aLiveSessionKeepsItsTracksAndDeletingItRemovesThem() throws {
        let tracks = [LibraryTrack(role: .me, fileName: "Microphone.caf"), LibraryTrack(role: .diarized, fileName: "Zoom.caf")]
        let session = Transcript(title: "Weekly sync", language: .english, libraryTracks: tracks)
        do {
            let library = try Library(storeURL: storeURL)
            try FileManager.default.createDirectory(at: library.folder(for: session.id), withIntermediateDirectories: true)
            try Data([1]).write(to: library.url(of: tracks[0], in: session))
            try library.save(session)
        }

        let reopened = try Library(storeURL: storeURL)
        #expect(try reopened.transcripts().first?.libraryTracks == tracks)
        #expect(reopened.folder(for: session.id).path.hasPrefix(storeURL.deletingLastPathComponent().path))

        let folder = reopened.folder(for: session.id)
        #expect(try reopened.audioSource(for: session.id) == .missing)
        try Data([2]).write(to: reopened.url(of: tracks[1], in: session))
        #expect(try reopened.audioSource(for: session.id) == .available(folder.appending(path: "Zoom.caf")))
        try Data([3]).write(to: folder.appending(path: Library.liveSessionMixFileName))
        #expect(try reopened.audioSource(for: session.id) == .available(folder.appending(path: Library.liveSessionMixFileName)))

        try reopened.delete(session.id)
        #expect(!FileManager.default.fileExists(atPath: reopened.folder(for: session.id).path))
    }
}
