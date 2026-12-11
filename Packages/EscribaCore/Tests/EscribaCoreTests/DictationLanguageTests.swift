import CohereMetal
import Foundation
import Testing
@testable import EscribaCore

/// Spanish speech dictated with the **Active Language** set to Spanish and to **Auto** both come out as Spanish.
/// Runs only with a real bundle and a Spanish clip:
/// `ESCRIBA_MODEL_FOLDER=/path/to/bundle ESCRIBA_SPANISH_CLIP=/path/to/es.wav swift test --filter DictationLanguageTests`
@Suite(.enabled(if: spanishTestEnvironment() != nil, "needs ESCRIBA_MODEL_FOLDER and ESCRIBA_SPANISH_CLIP"), .serialized)
@MainActor
struct DictationLanguageTests {
    @Test(arguments: [Language.spanish, .auto])
    func spanishClipComesOutSpanish(activeLanguage: Language) async throws {
        let (folder, clip) = try #require(spanishTestEnvironment())
        let manifestURL = URL(filePath: #filePath).appending(path: "../../../../../App/Resources/model-manifest.json").standardized
        let manifest = try ModelManifest(json: Data(contentsOf: manifestURL))
        let bundle = try await ModelProvisioner(manifest: manifest, customFolder: folder).ensureModel()
        let transcriber = try await CohereMetalTranscriber(bundle: bundle)

        let capture = FakeCapture()
        capture.recording = try AudioLoader.load16kMono(url: clip)
        let inserter = RecordingInserter()
        let clock = ManualClock()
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
        print("Active Language \(activeLanguage.rawValue):", text)
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        let spanish = words.filter(Self.spanishWords.contains).count
        let english = words.filter(Self.englishWords.contains).count
        #expect(spanish >= 3)
        #expect(spanish > english)
    }

    static let spanishWords: Set = ["de", "la", "el", "los", "las", "y", "en", "que", "una", "un", "por", "con", "para", "se", "del", "su", "después", "año"]
    static let englishWords: Set = ["the", "and", "of", "to", "in", "is", "with", "for", "that", "after", "year", "a"]
}

private func spanishTestEnvironment() -> (folder: URL, clip: URL)? {
    let env = ProcessInfo.processInfo.environment
    guard let folder = env["ESCRIBA_MODEL_FOLDER"], let clip = env["ESCRIBA_SPANISH_CLIP"] else { return nil }
    return (URL(filePath: folder, directoryHint: .isDirectory), URL(filePath: clip))
}
