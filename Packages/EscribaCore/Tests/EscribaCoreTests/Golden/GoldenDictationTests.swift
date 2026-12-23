import AppKit
import Synchronization
import Testing
@testable import EscribaCore

extension Golden {
    @MainActor @Suite struct Dictation {
        static let latencyTarget = GoldenAudio.dictationLatencyTarget

        /// From #14: the dictation fixture (at least 5 s) is inserted within the latency target of releasing the
        /// hotkey (150 ms with Nano), five times, each after an idle long enough for the GPU to clock down, as between
        /// real Dictations.
        @Test func insertedSoonAfterReleaseAndWithinItsWordErrorRate() async throws {
            let fixture = try GoldenAudio.fixture("dictation-en")
            let samples = try await Self.samples(of: fixture)
            let (runner, inserter) = Self.runner(dictating: samples, with: try await GoldenAudio.transcriber(), activity: nil)

            var latencies: [Duration] = []
            for _ in 0..<5 {
                try await Task.sleep(for: .seconds(4))
                latencies.append(try await Self.dictate(samples, with: runner))
            }

            let wer = WordErrorRate(reference: fixture.text, hypothesis: inserter.inserted.last ?? "")
            print("Inserted: \(inserter.inserted.last ?? ""), \(wer)")
            print("Release to insertion:", Self.formatted(latencies))
            #expect(inserter.inserted.count == latencies.count)
            #expect(latencies.allSatisfy { $0 <= Self.latencyTarget })
            #expect(wer.rate <= fixture.maxWER, "\(wer)")
        }

        /// From #21: dictates while a long File Transcription keeps the speech model busy. Without the Queue yielding
        /// (`yields` false, the behavior before #21) each Dictation waits behind the chunk in flight; with it, the Queue
        /// is paused at a chunk boundary by the time the hotkey is released.
        @Test(arguments: [false, true])
        func dictationDuringALongFileTranscription(yields: Bool) async throws {
            let fixture = try GoldenAudio.fixture("dictation-en")
            let samples = try await Self.samples(of: fixture)
            let transcriber = try await GoldenAudio.transcriber()
            let activity = InteractiveActivity()
            let (runner, inserter) = Self.runner(dictating: samples, with: transcriber, activity: yields ? activity : nil)
            let longFile = AudioTrack(samples: Array(repeating: samples, count: 60).flatMap { $0 })
            let chunks = Counter()

            let queue = Queue(activity: activity) { _ in }
            let id = queue.enqueue("long file") { report, checkpoint in
                let finalizer = Finalizer(transcriber: CountingTranscriber(transcriber, chunks), diarizer: OneVoiceDiarizer())
                while true {
                    _ = try await finalizer.finalize(
                        tracks: [longFile],
                        language: .english,
                        prior: Transcript(title: "long file", language: .english),
                        progress: { report(.finalizing, $0) },
                        checkpoint: checkpoint
                    )
                }
            }
            while chunks.value < 2 { try await Task.sleep(for: .milliseconds(10)) }

            var latencies: [Duration] = []
            var chunksDuringRelease: [Int] = []
            for _ in 0..<5 {
                try await Task.sleep(for: .seconds(2))
                let before = chunks.value
                latencies.append(try await Self.dictate(samples, with: runner))
                chunksDuringRelease.append(chunks.value - before)
                #expect(queue.items.first?.isRunningOrPaused == true)
            }
            queue.cancel(id)
            while !queue.items.isEmpty { try await Task.sleep(for: .milliseconds(10)) }

            print("Queue yields: \(yields). Release to insertion:", Self.formatted(latencies))
            print("File chunks transcribed during each Dictation: \(chunksDuringRelease)")
            #expect(inserter.inserted.count == latencies.count)
            if yields {
                #expect(latencies.allSatisfy { $0 <= Self.latencyTarget })
            }
        }

        /// The start sound plays just before the microphone opens, so its tail can land in the recording. Mixed whole
        /// into the first samples at the volume it plays at, louder than it reaches the microphone through the
        /// speakers, it neither changes the transcription of speech nor is transcribed on its own over silence.
        @Test func theStartSoundIsNotTranscribed() async throws {
            let fixture = try GoldenAudio.fixture("dictation-en")
            let speech = try await Self.samples(of: fixture)
            let transcriber = try await GoldenAudio.transcriber()
            let sound = try await AudioDecoder.decode(SystemDictationSounds.url(of: .start)).samples
            let silence = (0..<32_000).map { _ in Float.random(in: -0.001...0.001) }

            for volume in [SystemDictationSounds.volume, 1] {
                let start = sound.map { $0 * volume }
                let spoken = try await transcriber.transcribe(Self.mixing(start, into: speech), language: .english).text
                let alone = try await transcriber.transcribe(Self.mixing(start, into: silence), language: .english).text
                let wer = WordErrorRate(reference: fixture.text, hypothesis: spoken)
                print("Start sound at volume \(volume): speech \(wer), silence \"\(alone)\"")
                if volume == SystemDictationSounds.volume {
                    #expect(wer.rate <= fixture.maxWER, "\(wer)")
                    #expect(alone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "transcribed \"\(alone)\"")
                }
            }
        }

        private static func mixing(_ sound: [Float], into samples: [Float]) -> [Float] {
            var mixed = samples
            for (index, sample) in sound.prefix(samples.count).enumerated() {
                mixed[index] += sample
            }
            return mixed
        }

        /// Spanish dictated with the Active Language set to Spanish and to Auto both come out as the Spanish spoken.
        @Test(arguments: [Language.spanish, .auto])
        func spanishComesOutSpanish(activeLanguage: Language) async throws {
            let fixture = try GoldenAudio.fixture("conversation-es")
            let capture = FakeCapture()
            capture.recording = try await AudioDecoder.decode(fixture.audio).samples
            let inserter = RecordingInserter()
            let clock = ManualClock()
            let transcriber = try await GoldenAudio.transcriber()
            let runner = DictationRunner(
                capture: capture,
                inserter: inserter,
                indicator: FakeIndicator(),
                transcriber: { transcriber },
                activeLanguage: { activeLanguage },
                now: { clock.now }
            )

            runner.handle(.hotkeyDown)
            clock.advance(.seconds(5))
            runner.handle(.hotkeyUp)
            await runner.waitForTranscription()

            let text = try #require(inserter.inserted.first)
            let wer = WordErrorRate(reference: fixture.text, hypothesis: text)
            print("Active Language \(activeLanguage.rawValue): \(text), \(wer)")
            #expect(wer.rate <= fixture.maxWER, "\(wer)")
        }

        private static func samples(of fixture: GoldenFixture) async throws -> [Float] {
            let samples = try await AudioDecoder.decode(fixture.audio).samples
            try #require(samples.count >= 5 * 16_000, "the dictation fixture must be at least 5 s long")
            return samples
        }

        /// The inserter writes to a private pasteboard and never pastes, so nothing reaches the frontmost app. The real
        /// sounds play, quietly, so their cost counts against the target.
        private static func runner(
            dictating samples: [Float],
            with transcriber: CohereMetalTranscriber,
            activity: InteractiveActivity?
        ) -> (DictationRunner, SpyInserter) {
            let capture = FakeCapture()
            capture.recording = samples
            let pasteboard = NSPasteboard(name: .init("escriba-latency-\(UUID().uuidString)"))
            let inserter = SpyInserter(PasteboardTextInserter(pasteboard: pasteboard, restoreDelay: .zero, paste: {}))
            let runner = DictationRunner(
                capture: capture,
                inserter: inserter,
                indicator: FakeIndicator(),
                sounds: SystemDictationSounds(isEnabled: true),
                transcriber: { transcriber },
                activeLanguage: { .english },
                activity: activity
            )
            return (runner, inserter)
        }

        /// Holds the hotkey for the clip's length, releases it, and returns the time from release to insertion.
        private static func dictate(_ samples: [Float], with runner: DictationRunner) async throws -> Duration {
            runner.handle(.hotkeyDown)
            try await Task.sleep(for: .seconds(Double(samples.count) / AudioTrack.sampleRate))
            runner.handle(.hotkeyUp)
            await runner.waitForTranscription()
            return try #require(runner.lastLatency)
        }

        private static func formatted(_ latencies: [Duration]) -> [String] {
            latencies.map { $0.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1))) }
        }
    }
}

private final class Counter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}

private struct CountingTranscriber: Transcriber {
    let wrapped: CohereMetalTranscriber
    let counter: Counter

    init(_ wrapped: CohereMetalTranscriber, _ counter: Counter) {
        self.wrapped = wrapped
        self.counter = counter
    }

    func transcribe(_ samples: [Float], language: Language) async throws -> Transcription {
        defer { counter.increment() }
        return try await wrapped.transcribe(samples, language: language)
    }
}

private extension QueueItem {
    var isRunningOrPaused: Bool {
        switch state {
        case .running, .paused: true
        case .queued, .finished, .failed, .cancelled: false
        }
    }
}

@MainActor
private final class SpyInserter: TextInserter {
    private let wrapped: PasteboardTextInserter
    private(set) var inserted: [String] = []

    init(_ wrapped: PasteboardTextInserter) {
        self.wrapped = wrapped
    }

    func insert(_ text: String) {
        wrapped.insert(text)
        inserted.append(text)
    }
}
