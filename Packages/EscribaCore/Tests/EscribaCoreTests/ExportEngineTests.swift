import Foundation
import Testing
@testable import EscribaCore

/// Runs only with a real bundle and recording, which CI doesn't have:
/// `ESCRIBA_MODEL_FOLDER=/path/to/bundle ESCRIBA_EXPORT_AUDIO=/a.m4a swift test --filter ExportEngine`
/// Transcribes the recording, checks every subtitle cue against the real word timestamps, and writes each format
/// into the temporary directory so external tools can parse them (`ffprobe -count_packets transcript.srt`).
@Suite(.enabled(if: exportEnvironment() != nil, "needs ESCRIBA_MODEL_FOLDER and ESCRIBA_EXPORT_AUDIO"))
struct ExportEngineTests {
    @Test func realTranscriptExportsCuesThatLineUpWithItsWords() async throws {
        let (folder, audio) = try #require(exportEnvironment())
        let transcriber = try await CohereMetalTranscriber(bundle: ModelBundle(folder: folder, origin: .customFolder))
        let transcript = try await FileTranscription(transcriber: transcriber, diarizer: FluidAudioDiarizer()).run(audio)
        let words = transcript.utterances.flatMap(\.words)
        try #require(!words.isEmpty)

        let options = ExportOptions()
        let cues = Exporter.cues(transcript, options: options)
        for cue in cues {
            #expect(cue.lines.count <= options.maxLinesPerCue)
            #expect(cue.end - cue.start <= options.maxCueDuration)
            #expect(words.contains { $0.start == cue.start })
            #expect(words.contains { $0.end == cue.end })
        }
        #expect(cues.flatMap(\.lines).joined(separator: " ") == words.map(\.text).joined(separator: " "))

        let directory = URL.temporaryDirectory.appending(path: "escriba-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for format in ExportFormat.allCases {
            try Exporter.export(transcript, format: format)
                .write(to: directory.appending(path: "transcript.\(format.fileExtension)"), atomically: true, encoding: .utf8)
        }
        print("Utterances: \(transcript.utterances.count), words: \(words.count), cues: \(cues.count)")
        print("Exported to \(directory.path)")
    }
}

private func exportEnvironment() -> (folder: URL, audio: URL)? {
    let env = ProcessInfo.processInfo.environment
    guard let folder = env["ESCRIBA_MODEL_FOLDER"], let audio = env["ESCRIBA_EXPORT_AUDIO"] else { return nil }
    return (URL(filePath: folder, directoryHint: .isDirectory), URL(filePath: audio))
}
