import AppKit
import CohereMetal
import Testing
@testable import EscribaCore

/// The golden-audio latency check from #14. Runs only with a real bundle and a clip of at least 5 s:
/// `ESCRIBA_MODEL_FOLDER=/path/to/bundle ESCRIBA_TEST_CLIP=/path/to/clip.wav swift test --filter DictationLatency`
@Suite(.enabled(if: latencyTestEnvironment() != nil, "needs ESCRIBA_MODEL_FOLDER and ESCRIBA_TEST_CLIP"), .serialized)
@MainActor
struct DictationLatencyTests {
    static let target = Duration.milliseconds(150)
    static let clipSamples = 5 * 16_000

    @Test func fiveSecondClipIsInsertedWithin150msOfRelease() async throws {
        let (folder, clip) = try #require(latencyTestEnvironment())
        let samples = Array(try AudioLoader.load16kMono(url: clip).prefix(Self.clipSamples))
        try #require(samples.count == Self.clipSamples, "the clip must be at least 5 s long")

        let manifestURL = URL(filePath: #filePath).appending(path: "../../../../../App/Resources/model-manifest.json").standardized
        let manifest = try ModelManifest(json: Data(contentsOf: manifestURL))
        let bundle = try await ModelProvisioner(manifest: manifest, customFolder: folder).ensureModel()
        let transcriber = try await CohereMetalTranscriber(bundle: bundle)

        let capture = FakeCapture()
        capture.recording = samples
        let pasteboard = NSPasteboard(name: .init("escriba-latency-\(UUID().uuidString)"))
        let inserter = SpyInserter(PasteboardTextInserter(pasteboard: pasteboard, restoreDelay: .zero) {})
        let runner = DictationRunner(
            capture: capture,
            inserter: inserter,
            indicator: FakeIndicator(),
            transcriber: { transcriber },
            activeLanguage: { .english }
        )

        var latencies: [Duration] = []
        for _ in 0..<5 {
            // Long enough idle for the GPU to clock down, as between real dictations.
            try await Task.sleep(for: .seconds(4))
            runner.handle(.hotkeyDown)
            try await Task.sleep(for: .seconds(5))
            runner.handle(.hotkeyUp)
            await runner.waitForTranscription()
            latencies.append(try #require(runner.lastLatency))
        }

        print("Inserted:", inserter.inserted.last ?? "")
        print("Release to insertion:", latencies.map { $0.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1))) })
        #expect(inserter.inserted.count == latencies.count)
        #expect(latencies.allSatisfy { $0 <= Self.target })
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
