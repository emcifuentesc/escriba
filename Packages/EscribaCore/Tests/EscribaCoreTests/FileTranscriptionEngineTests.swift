import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import EscribaCore

/// Runs only with a real bundle and clips, which CI doesn't have:
/// `ESCRIBA_MODEL_FOLDER=/path/to/bundle ESCRIBA_TEST_CLIPS=/a.wav:/b.wav:/c.wav swift test --filter FileTranscriptionEngine`
/// Joins the clips into one m4a over 35 s, transcribes it as a File Transcription, and compares its words with the
/// clips transcribed one by one, so a word lost or repeated at a chunk boundary shows up as a difference.
/// Use clips in one language: with Auto, a chunk that switches language mid-way comes back in only one of them.
@Suite(.enabled(if: longFileEnvironment() != nil, "needs ESCRIBA_MODEL_FOLDER and ESCRIBA_TEST_CLIPS"))
struct FileTranscriptionEngineTests {
    @Test func longFileIsChunkedAndStitchedLikeItsClips() async throws {
        let (folder, clips) = try #require(longFileEnvironment())
        let transcriber = RecordingTranscriber(try await CohereMetalTranscriber(bundle: ModelBundle(folder: folder, origin: .customFolder)))
        let clipTracks = try await clips.asyncMap { try await AudioDecoder.decode($0) }
        let longFile = URL.temporaryDirectory.appending(path: "escriba-long-\(UUID().uuidString).m4a")
        try writeAAC(clipTracks.flatMap(\.samples), to: longFile)

        let transcript = try await FileTranscription(transcriber: transcriber, diarizer: OneVoiceDiarizer()).run(longFile)
        let chunks = transcriber.takeChunkLengths()

        var clipWords: [String] = []
        for track in clipTracks {
            clipWords += try await transcriber.transcribe(track.samples, language: .auto).words.map(\.text)
        }
        let fileWords = transcript.utterances.flatMap(\.words).map(\.text)
        let (missing, extra) = wordDifference(expected: clipWords.map(normalized), actual: fileWords.map(normalized))

        print("Duration: \(String(format: "%.1f", transcript.duration)) s in \(chunks.count) chunks of \(chunks.map { String(format: "%.1f", Double($0) / 16_000) }) s")
        print("Utterances: \(transcript.utterances.count), words: \(fileWords.count) (clips one by one: \(clipWords.count))")
        for utterance in transcript.utterances {
            print(String(format: "[%6.2f-%6.2f] ", utterance.start, utterance.end) + utterance.text)
        }
        print("Missing vs clips: \(missing)")
        print("Extra vs clips: \(extra)")

        #expect(chunks.count >= 2)
        #expect(chunks.allSatisfy { $0 <= 30 * 16_000 })
        #expect(transcript.speakers.count == 1)
        #expect(missing.count + extra.count <= max(2, clipWords.count / 50))
        let times = transcript.utterances.flatMap(\.words).map(\.start)
        #expect(times == times.sorted())
    }
}

private func longFileEnvironment() -> (folder: URL, clips: [URL])? {
    let env = ProcessInfo.processInfo.environment
    guard let folder = env["ESCRIBA_MODEL_FOLDER"], let clips = env["ESCRIBA_TEST_CLIPS"] else { return nil }
    return (URL(filePath: folder, directoryHint: .isDirectory), clips.split(separator: ":").map { URL(filePath: String($0)) })
}

private final class RecordingTranscriber: Transcriber {
    private let base: any Transcriber
    private let lengths = Mutex<[Int]>([])

    init(_ base: any Transcriber) { self.base = base }

    func takeChunkLengths() -> [Int] { lengths.withLock { value in defer { value = [] }; return value } }

    func transcribe(_ samples: [Float], language: Language) async throws -> Transcription {
        lengths.withLock { $0.append(samples.count) }
        return try await base.transcribe(samples, language: language)
    }
}

private func normalized(_ word: String) -> String {
    word.lowercased().filter { $0.isLetter || $0.isNumber }
}

/// Words in `expected` but not `actual`, and the other way round, outside their longest common subsequence.
private func wordDifference(expected: [String], actual: [String]) -> (missing: [String], extra: [String]) {
    var lcs = Array(repeating: Array(repeating: 0, count: actual.count + 1), count: expected.count + 1)
    for i in stride(from: expected.count - 1, through: 0, by: -1) {
        for j in stride(from: actual.count - 1, through: 0, by: -1) {
            lcs[i][j] = expected[i] == actual[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
        }
    }
    var missing: [String] = [], extra: [String] = []
    var i = 0, j = 0
    while i < expected.count || j < actual.count {
        if i < expected.count, j < actual.count, expected[i] == actual[j] {
            i += 1; j += 1
        } else if j == actual.count || (i < expected.count && lcs[i + 1][j] >= lcs[i][j + 1]) {
            missing.append(expected[i]); i += 1
        } else {
            extra.append(actual[j]); j += 1
        }
    }
    return (missing, extra)
}

private func writeAAC(_ samples: [Float], to url: URL) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    let file = try AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
    ])
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
    buffer.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
    try file.write(from: buffer)
}

private extension Array {
    func asyncMap<T>(_ transform: (Element) async throws -> T) async rethrows -> [T] {
        var results: [T] = []
        for element in self { results.append(try await transform(element)) }
        return results
    }
}
