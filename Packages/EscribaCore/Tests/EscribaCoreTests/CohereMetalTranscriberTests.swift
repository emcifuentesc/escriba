import CohereMetal
import Foundation
import Testing
@testable import EscribaCore

/// Runs only with a real bundle and clip, which CI doesn't have:
/// `ESCRIBA_MODEL_FOLDER=/path/to/bundle ESCRIBA_TEST_CLIP=/path/to/clip.wav swift test`
@Suite(.enabled(if: engineTestEnvironment() != nil, "needs ESCRIBA_MODEL_FOLDER and ESCRIBA_TEST_CLIP"))
struct CohereMetalTranscriberTests {
    @Test func customFolderBundleLoadsAndTranscribesWithWordTimestamps() async throws {
        let (folder, clip) = try #require(engineTestEnvironment())
        let manifestURL = URL(filePath: #filePath).appending(path: "../../../../../App/Resources/model-manifest.json").standardized
        let manifest = try ModelManifest(json: Data(contentsOf: manifestURL))
        let bundle = try await ModelProvisioner(manifest: manifest, customFolder: folder).ensureModel()
        let samples = try AudioLoader.load16kMono(url: clip)

        let transcriber = try await CohereMetalTranscriber(bundle: bundle)
        let transcription = try await transcriber.transcribe(samples, language: .auto)

        print("Transcription:", transcription.text)
        print("Words:", transcription.words.prefix(5).map { "\($0.text)@\($0.start)-\($0.end)" })
        #expect(!transcription.text.isEmpty)
        #expect(!transcription.words.isEmpty)
        #expect(transcription.words.allSatisfy { $0.start <= $0.end })
    }
}

private func engineTestEnvironment() -> (folder: URL, clip: URL)? {
    let env = ProcessInfo.processInfo.environment
    guard let folder = env["ESCRIBA_MODEL_FOLDER"], let clip = env["ESCRIBA_TEST_CLIP"] else { return nil }
    return (URL(filePath: folder, directoryHint: .isDirectory), URL(filePath: clip))
}
