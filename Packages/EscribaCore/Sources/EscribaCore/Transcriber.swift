import CohereMetal
import Foundation

/// The model's 14 languages, plus **Auto** to let it detect the language.
public enum Language: String, CaseIterable, Sendable, Codable {
    case auto
    case arabic = "ar"
    case german = "de"
    case greek = "el"
    case english = "en"
    case spanish = "es"
    case french = "fr"
    case italian = "it"
    case japanese = "ja"
    case korean = "ko"
    case dutch = "nl"
    case polish = "pl"
    case portuguese = "pt"
    case vietnamese = "vi"
    case chinese = "zh"

    /// Chinese and Japanese are timed token by token, which the engine doesn't support yet.
    public var hasWordTimestamps: Bool { self != .chinese && self != .japanese }
}

public struct TimedWord: Sendable, Equatable, Codable {
    public let text: String
    /// Seconds from the start of the samples.
    public let start: TimeInterval
    public let end: TimeInterval

    public init(text: String, start: TimeInterval, end: TimeInterval) {
        self.text = text
        self.start = start
        self.end = end
    }
}

public struct Transcription: Sendable, Equatable {
    public let text: String
    /// Empty for languages without word timestamps.
    public let words: [TimedWord]

    public init(text: String, words: [TimedWord]) {
        self.text = text
        self.words = words
    }
}

/// The single seam over the speech model.
public protocol Transcriber: Sendable {
    /// `samples` are 16 kHz mono in [-1, 1).
    func transcribe(_ samples: [Float], language: Language) async throws -> Transcription
    /// Keeps the GPU clocked up while someone is speaking, so the transcription after they stop is fast.
    func startKeepingWarm() async
    func stopKeepingWarm() async
}

extension Transcriber {
    public func startKeepingWarm() async {}
    public func stopKeepingWarm() async {}
}

public final class CohereMetalTranscriber: Transcriber {
    private let engine: CohereTranscriber

    /// Loads the weights onto the GPU, which takes a moment.
    public init(bundle: ModelBundle) async throws {
        engine = try CohereTranscriber(folder: bundle.folder)
        // The engine's first transcription costs ~100 ms more than later ones (M3 Pro); pay it here, not in
        // the first Dictation. Silence doesn't count: the engine skips it, so this is quiet noise.
        let noise = (0..<16_000).map { _ in Float.random(in: -0.05...0.05) }
        _ = try await engine.transcribe(noise, language: Language.english.rawValue, timestamps: true)
    }

    public func transcribe(_ samples: [Float], language: Language) async throws -> Transcription {
        let result = try await engine.transcribe(
            samples,
            language: language.rawValue,
            timestamps: language.hasWordTimestamps
        )
        return Transcription(
            text: result.text,
            words: result.words.map { TimedWord(text: $0.text, start: $0.start, end: $0.end) }
        )
    }

    public func startKeepingWarm() async {
        await engine.startKeepingWarm()
    }

    public func stopKeepingWarm() async {
        await engine.stopKeepingWarm()
    }
}
