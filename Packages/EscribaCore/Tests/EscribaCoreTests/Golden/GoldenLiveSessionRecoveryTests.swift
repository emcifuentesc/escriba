import Foundation
import Testing
@testable import EscribaCore

extension Golden {
    /// A Live Session killed with SIGKILL mid-recording, then recovered into a Transcript from what it left on disk.
    /// The session records in a child process, this test bundle relaunched to run only `RecordingUntilKilled`, so the
    /// kill is real. Needs what `LiveSessionCapture` needs.
    @Suite(.enabled(if: GoldenAudio.captureTestsRequested, "needs ESCRIBA_CAPTURE_TESTS=1"))
    @MainActor
    struct LiveSessionCrashRecovery {
        @Test func aSessionKilledMidRecordingIsRecoveredIntoATranscript() async throws {
            let fixture = try GoldenAudio.fixture("conversation-en")
            let storeURL = URL.temporaryDirectory.appending(path: "escriba-crash-recovery-\(UUID().uuidString)/Library.store")
            let player = try LiveSessionCapture.launch("/usr/bin/afplay", ["-v", "0.25", fixture.audio.path])
            defer { player.terminate() }
            _ = try await LiveSessionCapture.sourceApp(pid: player.processIdentifier)

            let child = try RecordingUntilKilled.launch(storeURL: storeURL, sourceAppPID: player.processIdentifier)
            try await RecordingUntilKilled.waitUntilRecording(child.output)
            try await Task.sleep(for: .seconds(8))
            kill(child.process.processIdentifier, SIGKILL)
            child.process.waitUntilExit()
            #expect(child.process.terminationReason == .uncaughtSignal && child.process.terminationStatus == SIGKILL)

            let library = try Library(storeURL: storeURL)
            let interrupted = try library.interruptedLiveSessions()
            #expect(interrupted.count == 1)
            let draft = try #require(interrupted.first)
            let folder = library.folder(for: draft.id)
            #expect(draft.libraryTracks == [LiveSessionRecording.microphoneTrack, LiveSessionRecording.sourceAppTrack])
            for track in draft.libraryTracks {
                let seconds = Double(try await AudioDecoder.decode(folder.appending(path: track.fileName)).samples.count) / 16_000
                print("\(track.fileName) left by the killed session: \(seconds) s")
                #expect(seconds >= 6 && seconds <= 10, "\(track.fileName) holds what was recorded up to the last flush")
            }

            let host = LibraryFinalizingHost(
                library: library,
                finalizer: LiveSessionFinalizer(transcriber: try await GoldenAudio.transcriber(), diarizer: try await GoldenAudio.diarizer())
            )
            let runner = LiveSessionRunner(host: host)
            runner.recover(draft, folder: folder)
            try await LiveSessionCapture.waitUntilIdle(runner)

            #expect(host.failures.isEmpty)
            let transcript = try #require(try library.transcripts().first { $0.id == draft.id })
            for utterance in transcript.utterances {
                print(String(format: "Recovered [%6.2f-%6.2f] %@: %@", utterance.start, utterance.end, transcript.speaker(utterance.speaker)?.name ?? "?", utterance.text))
            }
            let heard = Set(WordErrorRate.words(transcript.utterances.map(\.text).joined(separator: " ")))
            let played = Set(WordErrorRate.words(fixture.text))
            print("Words recovered that the fixture says: \(heard.intersection(played).count) of \(heard.count)")
            #expect(transcript.stage == .finalized)
            #expect(transcript.speakers.contains { $0.role == .me })
            #expect(heard.intersection(played).count >= 8)
            #expect(FileManager.default.fileExists(atPath: folder.appending(path: Library.liveSessionMixFileName).path))
            #expect(try library.interruptedLiveSessions().isEmpty)
        }
    }
}

private let recordUntilKilledStorePath = ProcessInfo.processInfo.environment["ESCRIBA_RECORD_UNTIL_KILLED_STORE"]

/// The child side of `LiveSessionCrashRecovery`: records a Live Session of the Source App whose pid it is given, keeping
/// its Draft Transcript in the Library at the store it is given, the way the app does, until it is killed.
@Suite(.enabled(if: recordUntilKilledStorePath != nil, "only runs as the child of LiveSessionCrashRecovery"))
@MainActor
struct RecordingUntilKilled {
    nonisolated static let ready = "Escriba recording until killed"

    @Test func recordUntilKilled() async throws {
        let storePath = try #require(recordUntilKilledStorePath)
        let pid = try #require(ProcessInfo.processInfo.environment["ESCRIBA_RECORD_UNTIL_KILLED_PID"].flatMap(pid_t.init))
        let library = try Library(storeURL: URL(filePath: storePath))
        let host = LibraryFinalizingHost(library: library, finalizer: nil)
        let runner = LiveSessionRunner(host: host)
        let id = UUID()
        try runner.start(
            id: id,
            sourceApp: try await Golden.LiveSessionCapture.sourceApp(pid: pid),
            language: .english,
            folder: library.folder(for: id)
        )
        print(Self.ready)
        fflush(stdout)
        try await Task.sleep(for: .seconds(120))
        Issue.record("was never killed")
    }

    /// Relaunches this test bundle the way `swift test` launched it, running only `recordUntilKilled`.
    static func launch(storeURL: URL, sourceAppPID: pid_t) throws -> (process: Process, output: FileHandle) {
        let arguments = ProcessInfo.processInfo.arguments
        let bundleIndex = try #require(arguments.firstIndex(of: "--test-bundle-path"), "not run by swift test: \(arguments)")
        let bundle = arguments[bundleIndex + 1]
        let process = Process()
        process.executableURL = URL(filePath: arguments[0])
        process.arguments = ["--test-bundle-path", bundle, "--filter", "recordUntilKilled", bundle, "--testing-library", "swift-testing"]
        process.environment = ProcessInfo.processInfo.environment.merging([
            "ESCRIBA_RECORD_UNTIL_KILLED_STORE": storeURL.path,
            "ESCRIBA_RECORD_UNTIL_KILLED_PID": String(sourceAppPID),
        ]) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        return (process, pipe.fileHandleForReading)
    }

    static func waitUntilRecording(_ output: FileHandle) async throws {
        try await withThrowingTaskGroup { group in
            group.addTask {
                for try await line in output.bytes.lines where line.contains(ready) { return }
                throw CancellationError()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            }
            try await group.next()
            group.cancelAll()
        }
    }
}

/// Keeps drafts and Finalizes into a Library the way the app's Live Session does.
@MainActor
private final class LibraryFinalizingHost: LiveSessionHost {
    let library: Library
    let finalizer: LiveSessionFinalizer?
    private(set) var failures: [String] = []

    init(library: Library, finalizer: LiveSessionFinalizer?) {
        self.library = library
        self.finalizer = finalizer
    }

    func showSilenceWarning(until: Date) {}
    func hideSilenceWarning() {}
    func showMicrophoneWarning() {}
    func hideMicrophoneWarning() {}
    func failed(_ error: any Error) { failures.append("\(error)") }

    func keepDraft(_ draft: Transcript, latency: Duration?) {
        do { try library.save(draft) } catch { failures.append("\(error)") }
    }

    func finalize(_ recorded: Transcript, folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try library.save(recorded)
        guard let finalizer else { return }
        try library.save(try await finalizer.run(recorded, folder: folder, progress: progress))
    }
}
