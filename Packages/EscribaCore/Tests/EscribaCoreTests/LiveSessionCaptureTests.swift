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

    @Test func whatPlaysWhilePausedIsNeitherInTheTracksNorInTheTranscript() async throws {
        let (modelFolder, clip) = try #require(liveSessionEnvironment())
        let folder = URL.temporaryDirectory.appending(path: "escriba-live-session-\(UUID().uuidString)", directoryHint: .isDirectory)
        let transcriber = try await CohereMetalTranscriber(bundle: ModelBundle(folder: modelFolder, origin: .customFolder))
        let diarizer = FluidAudioDiarizer(modelsDirectory: URL.temporaryDirectory.appending(path: "escriba-diarization-models"))
        try await diarizer.prepare()
        let host = FakeLiveSessionHost(finalizer: LiveSessionFinalizer(transcriber: transcriber, diarizer: diarizer))
        let runner = LiveSessionRunner(host: host)

        let player = try Self.launch("/usr/bin/afplay", [clip.path])
        let sourceApp = try await Self.sourceApp(pid: player.processIdentifier)
        let playing = ContinuousClock.now
        try runner.start(sourceApp: sourceApp, language: .english, folder: folder)
        try await Task.sleep(for: .seconds(6))
        runner.pause()
        let paused = ContinuousClock.now
        #expect(runner.session.state == .paused(recorded: runner.session.recorded(at: paused)))
        try await Task.sleep(for: .seconds(8))
        runner.resume()
        let resumed = ContinuousClock.now
        while player.isRunning {
            try await Task.sleep(for: .milliseconds(200))
        }
        try await Task.sleep(for: .seconds(1))
        let recorded = runner.session.recorded(at: .now)
        runner.stop()
        try await Self.waitUntilIdle(runner)
        let transcript = try #require(host.finalized)
        #expect(host.calls == ["finalize"])

        let pauseLength = (resumed - paused).timeInterval
        print("Recorded \(recorded.timeInterval) s, paused \(pauseLength) s")
        for track in transcript.libraryTracks {
            let seconds = Double(try await AudioDecoder.decode(folder.appending(path: track.fileName)).samples.count) / 16_000
            print("\(track.fileName): \(seconds) s")
            #expect(abs(seconds - recorded.timeInterval) < 0.75, "\(track.fileName) holds only the recorded time")
        }

        let clipSamples = try await AudioDecoder.decode(clip).samples
        let gapStart = Int(((paused - playing).timeInterval + 1) * 16_000)
        let gapEnd = Int(((resumed - playing).timeInterval - 1) * 16_000)
        let duringPause = try await transcriber.transcribe(Array(clipSamples[gapStart..<gapEnd]), language: .english).text
        let outsidePause = try await transcriber.transcribe(
            Array(clipSamples[..<max(gapStart - 32_000, 0)] + clipSamples[min(gapEnd + 32_000, clipSamples.count)...]),
            language: .english
        ).text
        let onlyDuringPause = Self.words(duringPause).subtracting(Self.words(outsidePause))
        let heard = Self.words(transcript.utterances.map(\.text).joined(separator: " "))
        print("Played while paused: \(duringPause)")
        for utterance in transcript.utterances {
            print(String(format: "[%6.2f-%6.2f] %@: %@", utterance.start, utterance.end, transcript.speaker(utterance.speaker)?.name ?? "?", utterance.text))
        }
        print("Words only played while paused: \(onlyDuringPause.sorted()), of which in the Transcript: \(onlyDuringPause.intersection(heard).sorted())")
        #expect(onlyDuringPause.count >= 3)
        #expect(onlyDuringPause.intersection(heard).count <= 1)
        #expect(transcript.utterances.allSatisfy { $0.end <= recorded.timeInterval + 0.5 })
    }

    @Test func silenceOnBothTracksWarnsThenStopsAndFinalizes() async throws {
        let folder = URL.temporaryDirectory.appending(path: "escriba-live-session-\(UUID().uuidString)", directoryHint: .isDirectory)
        let silence = URL.temporaryDirectory.appending(path: "escriba-silence-\(UUID().uuidString).caf")
        let writer = try TrackFileWriter(url: silence)
        try writer.append([Float](repeating: 0, count: 60 * 16_000))
        try writer.close()
        let host = FakeLiveSessionHost(finalizer: nil)
        let runner = LiveSessionRunner(host: host)

        let player = try Self.launch("/usr/bin/afplay", [silence.path])
        defer { player.terminate() }
        let sourceApp = try await Self.sourceApp(pid: player.processIdentifier)
        try runner.start(sourceApp: sourceApp, language: .english, folder: folder, silenceTimeout: .seconds(3), silenceGrace: .seconds(3))
        let started = ContinuousClock.now
        while host.calls.isEmpty, .now - started < .seconds(10) {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(host.calls == ["warning"])
        runner.keepRecording()
        let kept = ContinuousClock.now
        try await Self.waitUntilIdle(runner)
        let stoppedAfter = ContinuousClock.now - kept
        print("Calls: \(host.calls); stopped \(stoppedAfter) after Keep Recording")
        #expect(host.calls == ["warning", "hide", "warning", "hide", "finalize"])
        #expect(stoppedAfter >= .seconds(6) && stoppedAfter < .seconds(9))

        let microphone = try await AudioDecoder.decode(folder.appending(path: LiveSessionRecording.microphoneTrack.fileName)).samples
        print("Microphone track: \(Double(microphone.count) / 16_000) s, RMS \(Self.rms(microphone)), silence threshold \(LiveSession.defaultSilenceThreshold)")
    }

    static func waitUntilIdle(_ runner: LiveSessionRunner) async throws {
        let started = ContinuousClock.now
        while runner.session.state != .idle {
            guard ContinuousClock.now - started < .seconds(180) else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(100))
        }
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

@MainActor
final class FakeLiveSessionHost: LiveSessionHost {
    private(set) var calls: [String] = []
    private(set) var finalized: Transcript?
    private let finalizer: LiveSessionFinalizer?

    init(finalizer: LiveSessionFinalizer?) {
        self.finalizer = finalizer
    }

    func showSilenceWarning(until: Date) { calls.append("warning") }
    func hideSilenceWarning() { calls.append("hide") }
    func failed(_ error: any Error) { calls.append("failed: \(error)") }

    func finalize(_ recorded: Transcript, folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        calls.append("finalize")
        finalized = try await finalizer?.run(recorded, folder: folder, progress: progress) ?? recorded
    }
}

private func liveSessionEnvironment() -> (modelFolder: URL, clip: URL)? {
    let env = ProcessInfo.processInfo.environment
    guard let folder = env["ESCRIBA_MODEL_FOLDER"], let clip = env["ESCRIBA_LIVE_SESSION_CLIP"] else { return nil }
    return (URL(filePath: folder, directoryHint: .isDirectory), URL(filePath: clip))
}
