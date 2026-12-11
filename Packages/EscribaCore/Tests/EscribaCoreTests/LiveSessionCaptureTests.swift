import Foundation
import Synchronization
import Testing
@testable import EscribaCore

/// Records a real Live Session, so it runs only on request, with a model bundle, an English clip, and the System Audio
/// and Microphone permissions for the process running the tests. It plays the clip with `afplay` as the Source App and
/// has `say` speak in another process meanwhile, which must stay out of the Source App track:
/// `ESCRIBA_MODEL_FOLDER=/path/to/bundle ESCRIBA_LIVE_SESSION_CLIP=/path/to/clip.wav swift test --filter LiveSessionCapture`
@Suite(.enabled(if: liveSessionEnvironment() != nil, "needs ESCRIBA_MODEL_FOLDER and ESCRIBA_LIVE_SESSION_CLIP"), .serialized)
@MainActor
struct LiveSessionCaptureTests {
    static let intruder = "Purple elephants dance under the midnight moon."

    @Test func onlyTheSourceAppIsInItsTrackAndTheMicrophoneIsMe() async throws {
        let (modelFolder, clip) = try #require(liveSessionEnvironment())
        let folder = URL.temporaryDirectory.appending(path: "escriba-live-session-\(UUID().uuidString)", directoryHint: .isDirectory)
        let transcriber = try await CohereMetalTranscriber(bundle: ModelBundle(folder: modelFolder, origin: .customFolder))

        let player = try Self.launch("/usr/bin/afplay", [clip.path])
        let sourceApp = try await Self.sourceApp(pid: player.processIdentifier)
        print("Source App: \(sourceApp.name) (pid \(sourceApp.id), process objects \(sourceApp.processObjects))")
        let recording = try LiveSessionRecording(sourceApp: sourceApp, language: .english, folder: folder)

        try await Task.sleep(for: .seconds(1))
        let speaker = try Self.launch("/usr/bin/say", [Self.intruder])
        // A tap of its own on `say` proves its sound was there to leak, had the Source App tap let it in.
        let intruderSamples = Mutex<[Float]>([])
        let intruderTap = try SourceAppTap(try await Self.sourceApp(pid: speaker.processIdentifier)) { samples in
            intruderSamples.withLock { $0 += samples }
        }
        while player.isRunning || speaker.isRunning {
            try await Task.sleep(for: .milliseconds(200))
        }
        intruderTap.stop()
        let recorded = try await recording.stop()

        let intruderHeard = try await transcriber.transcribe(intruderSamples.withLock { $0 }, language: .english).text
        print("say, tapped on its own: \(intruderHeard)")
        #expect(Self.words(intruderHeard).contains("elephants"))

        let sourceAppTrack = try await AudioDecoder.decode(folder.appending(path: LiveSessionRecording.sourceAppTrack.fileName))
        let microphoneTrack = try await AudioDecoder.decode(folder.appending(path: LiveSessionRecording.microphoneTrack.fileName))
        print("Source App track: \(Double(sourceAppTrack.samples.count) / 16_000) s, RMS \(Self.rms(sourceAppTrack.samples))")
        print("Microphone track: \(Double(microphoneTrack.samples.count) / 16_000) s, RMS \(Self.rms(microphoneTrack.samples))")

        let reference = try await transcriber.transcribe(AudioDecoder.decode(clip).samples, language: .english).text
        let captured = try await transcriber.transcribe(sourceAppTrack.samples, language: .english).text
        print("Clip:            \(reference)")
        print("Source App track: \(captured)")
        let expected = Self.words(reference)
        let heard = Self.words(captured)
        let recall = Double(expected.filter(heard.contains).count) / Double(max(expected.count, 1))
        print("Clip words heard in the Source App track: \(Int(recall * 100))%")
        #expect(recall >= 0.8)
        #expect(!heard.contains("elephants") && !heard.contains("midnight"))

        let diarizer = FluidAudioDiarizer(modelsDirectory: URL.temporaryDirectory.appending(path: "escriba-diarization-models"))
        try await diarizer.prepare()
        let transcript = try await LiveSessionFinalizer(transcriber: transcriber, diarizer: diarizer).run(recorded, folder: folder)
        for utterance in transcript.utterances {
            let name = transcript.speaker(utterance.speaker)?.name ?? "?"
            print(String(format: "[%6.2f-%6.2f] %@: %@", utterance.start, utterance.end, name, utterance.text))
        }
        #expect(transcript.speakers.contains { $0.name == "Me" })
        #expect(transcript.libraryTracks == [LiveSessionRecording.microphoneTrack, LiveSessionRecording.sourceAppTrack])
        #expect(transcript.language == .english)
    }

    static func launch(_ executable: String, _ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        try process.run()
        return process
    }

    /// Waits for the process to start playing, which takes a moment after launch.
    static func sourceApp(pid: pid_t) async throws -> SourceApp {
        for _ in 0..<50 {
            if let app = SourceAppCatalog.running().first(where: { $0.id == pid && $0.isPlaying }) { return app }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CancellationError()
    }

    static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init))
    }

    static func rms(_ samples: [Float]) -> Float {
        (samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1))).squareRoot()
    }
}

private func liveSessionEnvironment() -> (modelFolder: URL, clip: URL)? {
    let env = ProcessInfo.processInfo.environment
    guard let folder = env["ESCRIBA_MODEL_FOLDER"], let clip = env["ESCRIBA_LIVE_SESSION_CLIP"] else { return nil }
    return (URL(filePath: folder, directoryHint: .isDirectory), URL(filePath: clip))
}
