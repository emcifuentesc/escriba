import Foundation
import Metal
import Testing
@testable import EscribaCore

/// The golden-audio suite: the real engines over recordings whose words and Speakers are known. It runs when a model
/// bundle and a Metal 4 GPU are there and is skipped otherwise, as in CI:
/// `ESCRIBA_MODEL_FOLDER=/path/to/bundle swift test --filter Golden`
/// Without `ESCRIBA_MODEL_FOLDER` it uses the bundle the app downloaded, if any. Its suites run one at a time so the
/// timings don't share the GPU.
@Suite(.enabled(if: GoldenAudio.unavailable == nil, Comment(rawValue: GoldenAudio.unavailable ?? "")), .serialized)
struct Golden {}

enum GoldenAudio {
    /// Tests that record from the real microphone or System Audio play sound and need permissions, so they run only on request.
    static let captureTestsRequested = ProcessInfo.processInfo.environment["ESCRIBA_CAPTURE_TESTS"] != nil

    static let directory = URL(filePath: #filePath).appending(path: "../../../GoldenAudio", directoryHint: .isDirectory).standardized
    /// Real recordings used with consent. Gitignored; the suite picks up whatever is in it.
    static let privateDirectory = directory.appending(path: "private", directoryHint: .isDirectory)

    static let modelFolder: Result<URL, Unavailable> = locateModel()

    /// Why the suite can't run here, or nil when it can.
    static let unavailable: String? = {
        guard MTLCreateSystemDefaultDevice()?.supportsFamily(.metal4) == true else { return "needs a Metal 4 GPU" }
        if case .failure(let reason) = modelFolder { return reason.description }
        return nil
    }()

    struct Unavailable: Error, CustomStringConvertible {
        let description: String
    }

    /// The 2.15B model takes about three times as long as Nano, so its Dictation target is looser.
    static let dictationLatencyTarget: Duration = {
        guard case .success(let folder) = modelFolder,
              let size = try? FileManager.default.attributesOfItem(atPath: folder.appending(path: "weights.bin").path)[.size] as? Int64
        else { return .milliseconds(150) }
        return .milliseconds(size > 1_000_000_000 ? 200 : 150)
    }()

    static func fixture(_ name: String) throws -> GoldenFixture {
        try #require(GoldenFixture.all.first { $0.name == name }, "no fixture \(name) in \(directory.path)")
    }

    static func transcriber() async throws -> CohereMetalTranscriber {
        try await engines.value.transcriber
    }

    static func diarizer() async throws -> FluidAudioDiarizer {
        try await engines.value.diarizer
    }

    /// Loaded once for the whole suite.
    private static let engines = Task {
        let transcriber = try await CohereMetalTranscriber(bundle: ModelBundle(folder: modelFolder.get(), origin: .customFolder))
        let diarizer = FluidAudioDiarizer()
        try await diarizer.prepare()
        return (transcriber: transcriber, diarizer: diarizer)
    }

    private static func locateModel() -> Result<URL, Unavailable> {
        let manifestURL = URL(filePath: #filePath).appending(path: "../../../../../../App/Resources/model-manifest.json").standardized
        guard let manifest = try? ModelManifest(json: Data(contentsOf: manifestURL)) else {
            return .failure(Unavailable(description: "can't read \(manifestURL.path)"))
        }
        let folder: URL
        if let path = ProcessInfo.processInfo.environment["ESCRIBA_MODEL_FOLDER"] {
            folder = URL(filePath: path, directoryHint: .isDirectory)
        } else if case .published(let pinned) = manifest.publication,
                  case let downloaded = ModelProvisioner.defaultModelsDirectory.appending(path: pinned.revision, directoryHint: .isDirectory),
                  FileManager.default.fileExists(atPath: downloaded.path) {
            folder = downloaded
        } else {
            return .failure(Unavailable(description: "needs a model bundle: set ESCRIBA_MODEL_FOLDER, or download the model in the app"))
        }
        let missing = manifest.files.map(\.path).filter { !FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
        guard missing.isEmpty else {
            return .failure(Unavailable(description: "the model bundle in \(folder.path) is missing \(missing.joined(separator: ", "))"))
        }
        return .success(folder)
    }
}

/// A recording, the text spoken in it (`<name>.txt` beside it), and optionally what else to expect (`<name>.json`):
/// its language, the highest word error rate allowed, how many Speakers, and when each voice starts a turn.
struct GoldenFixture: Sendable, CustomTestStringConvertible {
    struct Expectations: Decodable, Sendable {
        var language: Language?
        var maxWER: Double?
        var speakers: Int?
        /// Where each turn starts, with the index of the voice speaking it.
        var turns: [Turn]?
    }

    struct Turn: Decodable, Sendable {
        let start: TimeInterval
        let speaker: Int
    }

    static let audioExtensions: Set = ["m4a", "wav", "mp3", "aiff", "caf", "mp4", "mov"]

    /// The checked-in fixtures, then the private ones.
    static let all: [GoldenFixture] = load(from: GoldenAudio.directory) + load(from: GoldenAudio.privateDirectory)

    let audio: URL
    let text: String
    let expectations: Expectations

    var name: String { audio.deletingPathExtension().lastPathComponent }
    var testDescription: String { audio.deletingLastPathComponent() == GoldenAudio.privateDirectory ? "private/\(name)" : name }
    var language: Language { expectations.language ?? .auto }
    var maxWER: Double { expectations.maxWER ?? 0.25 }

    /// The voice speaking at `time`, by its index in `expectations.turns`.
    func voice(at time: TimeInterval) -> Int? {
        guard let turns = expectations.turns, let first = turns.first else { return nil }
        return (turns.last { $0.start <= time } ?? first).speaker
    }

    private static func load(from directory: URL) -> [GoldenFixture] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { audioExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { audio in
                let base = audio.deletingPathExtension()
                guard let text = try? String(contentsOf: base.appendingPathExtension("txt"), encoding: .utf8) else { return nil }
                let json = base.appendingPathExtension("json")
                guard FileManager.default.fileExists(atPath: json.path) else {
                    return GoldenFixture(audio: audio, text: text, expectations: Expectations())
                }
                do {
                    return GoldenFixture(audio: audio, text: text, expectations: try JSONDecoder().decode(Expectations.self, from: Data(contentsOf: json)))
                } catch {
                    fatalError("\(json.path): \(error)")
                }
            }
    }
}
