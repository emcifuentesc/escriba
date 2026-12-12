import Foundation
import Synchronization
import Testing
@testable import EscribaCore

extension Golden {
    /// Records real Live Sessions, so on top of the suite's needs it runs only with `ESCRIBA_CAPTURE_TESTS=1` and the
    /// System Audio and Microphone permissions for the process running the tests. It plays fixtures aloud with `afplay`
    /// as the Source App.
    @Suite(.enabled(if: GoldenAudio.captureTestsRequested, "needs ESCRIBA_CAPTURE_TESTS=1"))
    @MainActor
    struct LiveSessionCapture {
        static let intruder = "Purple elephants dance under the midnight moon."

        @Test func onlyTheSourceAppIsInItsTrackAndTheMicrophoneIsMe() async throws {
            let fixture = try GoldenAudio.fixture("dictation-en")
            let folder = URL.temporaryDirectory.appending(path: "escriba-live-session-\(UUID().uuidString)", directoryHint: .isDirectory)
            let transcriber = try await GoldenAudio.transcriber()

            let player = try Self.launch("/usr/bin/afplay", [fixture.audio.path])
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
            #expect(WordErrorRate.words(intruderHeard).contains("elephants"))

            let sourceAppTrack = try await AudioDecoder.decode(folder.appending(path: LiveSessionRecording.sourceAppTrack.fileName))
            let microphoneTrack = try await AudioDecoder.decode(folder.appending(path: LiveSessionRecording.microphoneTrack.fileName))
            print("Source App track: \(Double(sourceAppTrack.samples.count) / 16_000) s, RMS \(Self.rms(sourceAppTrack.samples))")
            print("Microphone track: \(Double(microphoneTrack.samples.count) / 16_000) s, RMS \(Self.rms(microphoneTrack.samples))")

            let captured = try await transcriber.transcribe(sourceAppTrack.samples, language: .english).text
            let wer = WordErrorRate(reference: fixture.text, hypothesis: captured)
            print("Source App track: \(captured), \(wer)")
            #expect(wer.rate <= 0.2, "\(wer)")
            let heard = WordErrorRate.words(captured)
            #expect(!heard.contains("elephants") && !heard.contains("midnight"))

            let transcript = try await LiveSessionFinalizer(transcriber: transcriber, diarizer: try await GoldenAudio.diarizer()).run(recorded, folder: folder)
            for utterance in transcript.utterances {
                let name = transcript.speaker(utterance.speaker)?.name ?? "?"
                print(String(format: "[%6.2f-%6.2f] %@: %@", utterance.start, utterance.end, name, utterance.text))
            }
            #expect(transcript.speakers.contains { $0.name == "Me" })
            #expect(transcript.libraryTracks == [LiveSessionRecording.microphoneTrack, LiveSessionRecording.sourceAppTrack])
            #expect(transcript.language == .english)
        }

        /// Plays the English conversation, which is long enough to pause in the middle of, and stops it 4 s after resuming
        /// to keep the sound short.
        @Test func whatPlaysWhilePausedIsNeitherInTheTracksNorInTheTranscript() async throws {
            let clip = try GoldenAudio.fixture("conversation-en").audio
            let folder = URL.temporaryDirectory.appending(path: "escriba-live-session-\(UUID().uuidString)", directoryHint: .isDirectory)
            let transcriber = try await GoldenAudio.transcriber()
            let host = FakeLiveSessionHost(finalizer: LiveSessionFinalizer(transcriber: transcriber, diarizer: try await GoldenAudio.diarizer()))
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
            try await Task.sleep(for: .seconds(4))
            player.terminate()
            player.waitUntilExit()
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
            let onlyDuringPause = Set(WordErrorRate.words(duringPause)).subtracting(WordErrorRate.words(outsidePause))
            let heard = Set(WordErrorRate.words(transcript.utterances.map(\.text).joined(separator: " ")))
            print("Played while paused: \(duringPause)")
            for utterance in transcript.utterances {
                print(String(format: "[%6.2f-%6.2f] %@: %@", utterance.start, utterance.end, transcript.speaker(utterance.speaker)?.name ?? "?", utterance.text))
            }
            print("Words only played while paused: \(onlyDuringPause.sorted()), of which in the Transcript: \(onlyDuringPause.intersection(heard).sorted())")
            #expect(onlyDuringPause.count >= 3)
            #expect(onlyDuringPause.intersection(heard).count <= 1)
            #expect(transcript.utterances.allSatisfy { $0.end <= recorded.timeInterval + 0.5 })
        }

        /// From #17: plays the English conversation quietly and prints each Draft Utterance as it arrives, then the
        /// Transcript Finalize puts in its place.
        @Test func draftUtterancesArriveWhileRecordingAndFinalizeReplacesThem() async throws {
            let fixture = try GoldenAudio.fixture("conversation-en")
            let folder = URL.temporaryDirectory.appending(path: "escriba-live-session-\(UUID().uuidString)", directoryHint: .isDirectory)
            let transcriber = try await GoldenAudio.transcriber()
            let voiceActivity = SileroVoiceActivity(modelsDirectory: URL.temporaryDirectory.appending(path: "escriba-vad-models"))
            let host = FakeLiveSessionHost(finalizer: LiveSessionFinalizer(transcriber: transcriber, diarizer: try await GoldenAudio.diarizer()))
            var previous: [Utterance] = []
            host.onDraft = { draft, latency in
                for utterance in draft.utterances where !previous.contains(utterance) {
                    let arrival = latency.map { String(format: "%4.0f ms after its speech ended", $0.timeInterval * 1000) } ?? "ended by a pause or Stop"
                    print(String(format: "Draft [%6.2f-%6.2f] %@, %@: %@",
                                 utterance.start, utterance.end, draft.speaker(utterance.speaker)?.name ?? "?", arrival, utterance.text))
                }
                previous = draft.utterances
            }
            let runner = LiveSessionRunner(host: host)

            let player = try Self.launch("/usr/bin/afplay", ["-v", "0.25", fixture.audio.path])
            let sourceApp = try await Self.sourceApp(pid: player.processIdentifier)
            try runner.start(
                sourceApp: sourceApp,
                language: .english,
                folder: folder,
                drafting: Drafting(voiceActivity: voiceActivity, transcriber: { transcriber })
            )
            while player.isRunning {
                try await Task.sleep(for: .milliseconds(200))
            }
            try await Task.sleep(for: .seconds(1))
            let drafted = host.drafts.last?.draft.utterances ?? []
            runner.stop()
            try await Self.waitUntilIdle(runner)
            let transcript = try #require(host.finalized)

            let latencies = host.drafts.compactMap(\.latency)
            let draftWER = WordErrorRate(reference: fixture.text, hypothesis: drafted.map(\.text).joined(separator: " "))
            print("Draft Utterances before Stop: \(drafted.count); saves: \(host.drafts.count); \(draftWER)")
            for utterance in transcript.utterances {
                print(String(format: "Final [%6.2f-%6.2f] %@: %@", utterance.start, utterance.end, transcript.speaker(utterance.speaker)?.name ?? "?", utterance.text))
            }
            #expect(host.drafts.first.map { $0.draft.utterances.isEmpty && $0.latency == nil } == true)
            #expect(drafted.count >= 2)
            #expect(latencies.allSatisfy { $0 <= DraftLatency.target })
            #expect(draftWER.rate <= 0.25, "\(draftWER)")
            #expect(transcript.stage == .finalized)
            #expect(host.calls == ["finalize"])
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

        /// From #18, why a Live Session records the microphone without voice processing. Plays a short clip quietly as
        /// the Source App twice, tapping it from the start and starting the microphone 2 s in, without and then with
        /// voice processing. Prints the Source App track's level after the microphone started relative to before, and
        /// how much of the Source App the microphone heard: the correlation of their 10 ms loudness at the best lag up to
        /// 0.5 s, and the clip's words in its transcription. Echo only reaches the microphone from speakers, so the
        /// second part means something only on the Mac's speakers.
        @Test func voiceProcessingAndTheSourceAppTap() async throws {
            let fixture = try GoldenAudio.fixture("dictation-en")
            let transcriber = try await GoldenAudio.transcriber()
            let played = Set(WordErrorRate.words(fixture.text))
            print("Output route: \(AudioOutputRoute.current())")
            for voiceProcessing in [false, true] {
                let player = try Self.launch("/usr/bin/afplay", ["-v", "0.25", fixture.audio.path])
                let sourceApp = try await Self.sourceApp(pid: player.processIdentifier)
                let sourceSamples = Mutex<[Float]>([])
                let microphoneSamples = Mutex<[Float]>([])
                let tap = try SourceAppTap(sourceApp) { samples in sourceSamples.withLock { $0 += samples } }
                try await Task.sleep(for: .seconds(2))
                let microphone = MicrophoneStream(voiceProcessing: voiceProcessing)
                let starting = ContinuousClock.now
                let tappedBefore = sourceSamples.withLock(\.count)
                try microphone.start { samples in microphoneSamples.withLock { $0 += samples } }
                let started = ContinuousClock.now
                while player.isRunning {
                    try await Task.sleep(for: .milliseconds(100))
                }
                microphone.stop()
                tap.stop()
                let elapsed = (ContinuousClock.now - started).timeInterval
                let source = sourceSamples.withLock(\.self)
                let heard = microphoneSamples.withLock(\.self)

                let settle = 16_000
                let before = Self.rms(Array(source[settle / 2..<tappedBefore]))
                let after = Self.rms(Array(source[min(tappedBefore + settle, source.count)..<max(source.count - settle / 2, tappedBefore + settle)]))
                let change = 20 * log10(Double(after / before))
                let echoed = WordErrorRate.words(try await transcriber.transcribe(heard, language: .english).text)
                print(String(
                    format: "Voice processing %@: the microphone started in %.2f s and recorded %.2f s of %.2f s; Source App level %+.1f dB once it started; microphone RMS %.4f, loudness correlation with the Source App %.2f, clip words heard %d of %d",
                    voiceProcessing ? "on" : "off", (started - starting).timeInterval, Double(heard.count) / 16_000, elapsed, change,
                    Self.rms(heard), Self.loudnessCorrelation(Array(source[tappedBefore...]), heard), echoed.filter(played.contains).count, played.count
                ))
                #expect(abs(Double(heard.count) / 16_000 - elapsed) < 0.3, "the microphone records from when it started")
                if !voiceProcessing {
                    #expect(abs(change) < 3, "the plain microphone leaves the Source App alone")
                }
            }
        }

        static func loudnessCorrelation(_ a: [Float], _ b: [Float]) -> Double {
            let window = 160
            func loudness(_ samples: [Float]) -> [Double] {
                stride(from: 0, to: samples.count - window + 1, by: window).map { start in
                    Double((samples[start..<start + window].reduce(0) { $0 + $1 * $1 } / Float(window)).squareRoot())
                }
            }
            let x = loudness(a), y = loudness(b)
            func pearson(_ x: ArraySlice<Double>, _ y: ArraySlice<Double>) -> Double {
                let n = Double(x.count)
                guard n > 1 else { return 0 }
                let mx = x.reduce(0, +) / n, my = y.reduce(0, +) / n
                var sxy = 0.0, sxx = 0.0, syy = 0.0
                for (p, q) in zip(x, y) {
                    sxy += (p - mx) * (q - my)
                    sxx += (p - mx) * (p - mx)
                    syy += (q - my) * (q - my)
                }
                return sxx > 0 && syy > 0 ? sxy / (sxx * syy).squareRoot() : 0
            }
            return (0...50).map { lag in
                let count = min(x.count, y.count - lag)
                return count > 1 ? pearson(x[0..<count], y[lag..<lag + count]) : 0
            }.max() ?? 0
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

        static func rms(_ samples: [Float]) -> Float {
            (samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1))).squareRoot()
        }
    }
}

@MainActor
private final class FakeLiveSessionHost: LiveSessionHost {
    private(set) var calls: [String] = []
    private(set) var finalized: Transcript?
    private(set) var drafts: [(draft: Transcript, latency: Duration?)] = []
    var onDraft: (Transcript, Duration?) -> Void = { _, _ in }
    private let finalizer: LiveSessionFinalizer?

    init(finalizer: LiveSessionFinalizer?) {
        self.finalizer = finalizer
    }

    func showSilenceWarning(until: Date) { calls.append("warning") }
    func hideSilenceWarning() { calls.append("hide") }
    func showMicrophoneWarning() { calls.append("microphone") }
    func hideMicrophoneWarning() { calls.append("microphone back") }

    func keepDraft(_ draft: Transcript, latency: Duration?) {
        drafts.append((draft, latency))
        onDraft(draft, latency)
    }
    func failed(_ error: any Error) { calls.append("failed: \(error)") }

    func finalize(_ recorded: Transcript, folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        calls.append("finalize")
        finalized = try await finalizer?.run(recorded, folder: folder, progress: progress) ?? recorded
    }
}

