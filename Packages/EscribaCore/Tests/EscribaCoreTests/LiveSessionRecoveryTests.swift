import Foundation
import Testing
@testable import EscribaCore

@MainActor @Suite struct LiveSessionRecoveryTests {
    let storeURL = URL.temporaryDirectory.appending(path: "EscribaCoreTests-\(UUID().uuidString)/Library.store")
    static let tracks = [LiveSessionRecording.microphoneTrack, LiveSessionRecording.sourceAppTrack]

    static func draft(createdAt: Date = .now, tracks: [LibraryTrack] = tracks) -> Transcript {
        var draft = Transcript(
            title: "Zoom, standup",
            createdAt: createdAt,
            language: .spanish,
            speakers: [LiveDraft.me],
            libraryTracks: tracks
        )
        draft.insertDraft(Utterance(speaker: 1, start: 0.5, end: 1.5, text: "Hola a todos.", words: []), by: LiveDraft.me)
        return draft
    }

    static func finalized(_ draft: Transcript) -> Transcript {
        Transcript(
            id: draft.id,
            title: draft.title,
            createdAt: draft.createdAt,
            language: draft.language,
            stage: .finalized,
            speakers: [LiveDraft.me],
            utterances: draft.utterances,
            libraryTracks: draft.libraryTracks
        )
    }

    /// Leaves `fileNames` in the session's folder as a crash would: flushed samples, data size never written.
    static func writeUnclosedTracks(_ fileNames: [String], for id: UUID, in library: Library) throws {
        let folder = library.folder(for: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in fileNames {
            let writer = try TrackFileWriter(url: folder.appending(path: name), flushLength: 1_600)
            try writer.append([Float](repeating: 0.1, count: 16_000))
        }
    }

    static let fileNames = tracks.map(\.fileName)

    @Test func aDraftWithTracksOnDiskIsInterrupted() throws {
        let library = try Library(storeURL: storeURL)
        let draft = Self.draft()
        try library.save(draft)
        try Self.writeUnclosedTracks(Self.fileNames, for: draft.id, in: library)

        #expect(try library.interruptedLiveSessions() == [draft])
    }

    @Test func theRunningSessionIsNotInterrupted() throws {
        let library = try Library(storeURL: storeURL)
        let draft = Self.draft()
        try library.save(draft)
        try Self.writeUnclosedTracks(Self.fileNames, for: draft.id, in: library)

        #expect(try library.interruptedLiveSessions(excluding: draft.id).isEmpty)
    }

    @Test func finalizedSessionsAndFileTranscriptionsAreNotInterrupted() throws {
        let library = try Library(storeURL: storeURL)
        let session = Self.finalized(Self.draft())
        try library.save(session)
        try Self.writeUnclosedTracks(Self.fileNames, for: session.id, in: library)
        try library.save(Transcript(title: "interview.m4a", language: .auto, originalFileBookmark: Data([1])))

        #expect(try library.interruptedLiveSessions().isEmpty)
    }

    @Test func aFolderOfTracksWithNoTranscriptGetsADraftRebuiltFromIt() throws {
        let library = try Library(storeURL: storeURL)
        let id = UUID()
        try Self.writeUnclosedTracks([LiveSessionRecording.sourceAppTrack.fileName], for: id, in: library)

        let interrupted = try #require(try library.interruptedLiveSessions().first)

        #expect(interrupted.id == id)
        #expect(interrupted.stage == .draft)
        #expect(interrupted.language == .auto)
        #expect(interrupted.speakers == [LiveDraft.me])
        #expect(interrupted.libraryTracks == [LiveSessionRecording.sourceAppTrack])
        #expect(interrupted.title.hasPrefix("Interrupted Live Session"))
    }

    @Test func onlyTracksOnDiskAreKeptAndASessionWithNoneIsLeftOut() throws {
        let library = try Library(storeURL: storeURL)
        let partial = Self.draft(createdAt: Date(timeIntervalSince1970: 2_000))
        let silent = Self.draft(createdAt: Date(timeIntervalSince1970: 1_000))
        try library.save(partial)
        try library.save(silent)
        try Self.writeUnclosedTracks([LiveSessionRecording.microphoneTrack.fileName], for: partial.id, in: library)
        try FileManager.default.createDirectory(at: library.folder(for: silent.id), withIntermediateDirectories: true)

        #expect(try library.interruptedLiveSessions().map(\.libraryTracks) == [[LiveSessionRecording.microphoneTrack]])
    }

    @Test func newestFirst() throws {
        let library = try Library(storeURL: storeURL)
        let older = Self.draft(createdAt: Date(timeIntervalSince1970: 1_000))
        let newer = Self.draft(createdAt: Date(timeIntervalSince1970: 2_000))
        for draft in [older, newer] {
            try library.save(draft)
            try Self.writeUnclosedTracks(Self.fileNames, for: draft.id, in: library)
        }

        #expect(try library.interruptedLiveSessions().map(\.id) == [newer.id, older.id])
    }

    @Test func discardingRemovesTheDraftAndItsTracks() throws {
        let library = try Library(storeURL: storeURL)
        let draft = Self.draft()
        let orphan = UUID()
        try library.save(draft)
        try Self.writeUnclosedTracks(Self.fileNames, for: draft.id, in: library)
        try Self.writeUnclosedTracks(Self.fileNames, for: orphan, in: library)

        for interrupted in try library.interruptedLiveSessions() { try library.delete(interrupted.id) }

        #expect(try library.interruptedLiveSessions().isEmpty)
        #expect(try library.transcripts().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: library.folder(for: draft.id).path))
        #expect(!FileManager.default.fileExists(atPath: library.folder(for: orphan).path))
    }

    @Test func recoveringFinalizesTheDraftFromItsFolderThenGoesIdle() async throws {
        let library = try Library(storeURL: storeURL)
        let draft = Self.draft()
        try library.save(draft)
        try Self.writeUnclosedTracks(Self.fileNames, for: draft.id, in: library)
        let host = RecoveryHost(library: library)
        let runner = LiveSessionRunner(host: host)

        let interrupted = try #require(try library.interruptedLiveSessions().first)
        runner.recover(interrupted, folder: library.folder(for: interrupted.id))

        #expect(runner.session.state == .finalizing(progress: 0))
        #expect(runner.recovering == interrupted)
        #expect(runner.recording == nil)
        try await host.waitUntilIdle(runner)
        #expect(host.finalized.map(\.id) == [draft.id])
        #expect(host.folders == [library.folder(for: draft.id)])
        #expect(runner.recovering == nil)
        #expect(try library.transcripts().map(\.stage) == [.finalized])
        #expect(try library.interruptedLiveSessions().isEmpty)
    }

    @Test func recoveringAgainWhileFinalizingStartsNoSecondFinalize() async throws {
        let library = try Library(storeURL: storeURL)
        let draft = Self.draft()
        try library.save(draft)
        try Self.writeUnclosedTracks(Self.fileNames, for: draft.id, in: library)
        let host = RecoveryHost(library: library)
        let runner = LiveSessionRunner(host: host)

        runner.recover(draft, folder: library.folder(for: draft.id))
        runner.recover(draft, folder: library.folder(for: draft.id))
        try await host.waitUntilIdle(runner)

        #expect(host.finalized.count == 1)
    }

    /// Escriba quits in the middle of a recovery: the draft and tracks are still there, so the next launch offers it
    /// again and a second recovery ends in the same Transcript.
    @Test func aRecoveryCutShortIsOfferedAgainAndConverges() async throws {
        let draft = Self.draft()
        do {
            let library = try Library(storeURL: storeURL)
            try library.save(draft)
            try Self.writeUnclosedTracks(Self.fileNames, for: draft.id, in: library)
            let host = RecoveryHost(library: library)
            host.quitsMidFinalize = true
            let runner = LiveSessionRunner(host: host)
            runner.recover(draft, folder: library.folder(for: draft.id))
            try await host.waitUntilIdle(runner)
            #expect(host.finalized.isEmpty)
        }

        let relaunched = try Library(storeURL: storeURL)
        let interrupted = try #require(try relaunched.interruptedLiveSessions().first)
        #expect(interrupted.id == draft.id)
        let host = RecoveryHost(library: relaunched)
        let runner = LiveSessionRunner(host: host)
        runner.recover(interrupted, folder: relaunched.folder(for: interrupted.id))
        try await host.waitUntilIdle(runner)

        #expect(try relaunched.transcripts() == [Self.finalized(draft)])
        #expect(try relaunched.interruptedLiveSessions().isEmpty)
    }

    @Test func aFailedRecoveryReportsItAndLeavesTheSessionToRecoverLater() async throws {
        let library = try Library(storeURL: storeURL)
        let draft = Self.draft()
        try library.save(draft)
        try Self.writeUnclosedTracks(Self.fileNames, for: draft.id, in: library)
        let host = RecoveryHost(library: library)
        host.quitsMidFinalize = true
        let runner = LiveSessionRunner(host: host)

        runner.recover(draft, folder: library.folder(for: draft.id))
        try await host.waitUntilIdle(runner)

        #expect(host.failures.count == 1)
        #expect(try library.interruptedLiveSessions().map(\.id) == [draft.id])
    }
}

/// Finalizes the way the app does: keeps the draft first, then the finalized Transcript, both in the Library.
@MainActor
private final class RecoveryHost: LiveSessionHost {
    struct QuitMidFinalize: Error {}

    let library: Library
    var quitsMidFinalize = false
    private(set) var finalized: [Transcript] = []
    private(set) var folders: [URL] = []
    private(set) var failures: [String] = []

    init(library: Library) {
        self.library = library
    }

    func showSilenceWarning(until: Date) {}
    func hideSilenceWarning() {}
    func showMicrophoneWarning() {}
    func hideMicrophoneWarning() {}
    func keepDraft(_ draft: Transcript, latency: Duration?) {}
    func failed(_ error: any Error) { failures.append("\(error)") }

    func finalize(_ recorded: Transcript, folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try library.save(recorded)
        folders.append(folder)
        try await Task.sleep(for: .milliseconds(20))
        if quitsMidFinalize { throw QuitMidFinalize() }
        progress(1)
        let transcript = LiveSessionRecoveryTests.finalized(recorded)
        try library.save(transcript)
        finalized.append(transcript)
    }

    func waitUntilIdle(_ runner: LiveSessionRunner) async throws {
        let started = ContinuousClock.now
        while runner.session.state != .idle {
            guard ContinuousClock.now - started < .seconds(5) else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
