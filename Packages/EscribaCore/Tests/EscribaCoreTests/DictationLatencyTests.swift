import AppKit
import CohereMetal
import Synchronization
import Testing
@testable import EscribaCore

/// The golden-audio latency checks from #14 and #21. Run only with a real bundle and a clip of at least 5 s:
/// `ESCRIBA_MODEL_FOLDER=/path/to/bundle ESCRIBA_TEST_CLIP=/path/to/clip.wav swift test --filter DictationLatency`
@Suite(.enabled(if: latencyTestEnvironment() != nil, "needs ESCRIBA_MODEL_FOLDER and ESCRIBA_TEST_CLIP"), .serialized)
@MainActor
struct DictationLatencyTests {
    static let target = Duration.milliseconds(150)
    static let clipSamples = 5 * 16_000

    @Test func fiveSecondClipIsInsertedWithin150msOfRelease() async throws {
        let (samples, transcriber) = try await Self.setUp()
        let (runner, inserter) = Self.runner(dictating: samples, with: transcriber, activity: nil)

        var latencies: [Duration] = []
        for _ in 0..<5 {
            // Long enough idle for the GPU to clock down, as between real dictations.
            try await Task.sleep(for: .seconds(4))
            latencies.append(try await Self.dictate(with: runner))
        }

        print("Inserted:", inserter.inserted.last ?? "")
        print("Release to insertion:", Self.formatted(latencies))
        #expect(inserter.inserted.count == latencies.count)
        #expect(latencies.allSatisfy { $0 <= Self.target })
    }

    /// Dictates while a long File Transcription keeps the speech model busy. Without the Queue yielding (`yields`
    /// false, the behavior before #21) each Dictation waits behind the chunk in flight; with it, the Queue is paused
    /// at a chunk boundary by the time the hotkey is released.
    @Test(arguments: [false, true])
    func dictationDuringALongFileTranscription(yields: Bool) async throws {
        let (samples, transcriber) = try await Self.setUp()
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
            latencies.append(try await Self.dictate(with: runner))
            chunksDuringRelease.append(chunks.value - before)
            #expect(queue.items.first?.isRunningOrPaused == true)
        }
        queue.cancel(id)
        while !queue.items.isEmpty { try await Task.sleep(for: .milliseconds(10)) }

        print("Queue yields: \(yields). Release to insertion:", Self.formatted(latencies))
        print("File chunks transcribed during each Dictation: \(chunksDuringRelease)")
        #expect(inserter.inserted.count == latencies.count)
        if yields {
            #expect(latencies.allSatisfy { $0 <= Self.target })
        }
    }

    private static func setUp() async throws -> ([Float], CohereMetalTranscriber) {
        let (folder, clip) = try #require(latencyTestEnvironment())
        let samples = Array(try AudioLoader.load16kMono(url: clip).prefix(clipSamples))
        try #require(samples.count == clipSamples, "the clip must be at least 5 s long")

        let manifestURL = URL(filePath: #filePath).appending(path: "../../../../../App/Resources/model-manifest.json").standardized
        let manifest = try ModelManifest(json: Data(contentsOf: manifestURL))
        let bundle = try await ModelProvisioner(manifest: manifest, customFolder: folder).ensureModel()
        return (samples, try await CohereMetalTranscriber(bundle: bundle))
    }

    /// The inserter writes to a private pasteboard and never pastes, so nothing reaches the frontmost app.
    private static func runner(
        dictating samples: [Float],
        with transcriber: CohereMetalTranscriber,
        activity: InteractiveActivity?
    ) -> (DictationRunner, SpyInserter) {
        let capture = FakeCapture()
        capture.recording = samples
        let pasteboard = NSPasteboard(name: .init("escriba-latency-\(UUID().uuidString)"))
        let inserter = SpyInserter(PasteboardTextInserter(pasteboard: pasteboard, restoreDelay: .zero) {})
        let runner = DictationRunner(
            capture: capture,
            inserter: inserter,
            indicator: FakeIndicator(),
            transcriber: { transcriber },
            activeLanguage: { .english },
            activity: activity
        )
        return (runner, inserter)
    }

    /// Holds the hotkey for the clip's length, releases it, and returns the time from release to insertion.
    private static func dictate(with runner: DictationRunner) async throws -> Duration {
        runner.handle(.hotkeyDown)
        try await Task.sleep(for: .seconds(5))
        runner.handle(.hotkeyUp)
        await runner.waitForTranscription()
        return try #require(runner.lastLatency)
    }

    private static func formatted(_ latencies: [Duration]) -> [String] {
        latencies.map { $0.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1))) }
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

private func latencyTestEnvironment() -> (folder: URL, clip: URL)? {
    let env = ProcessInfo.processInfo.environment
    guard let folder = env["ESCRIBA_MODEL_FOLDER"], let clip = env["ESCRIBA_TEST_CLIP"] else { return nil }
    return (URL(filePath: folder, directoryHint: .isDirectory), URL(filePath: clip))
}
