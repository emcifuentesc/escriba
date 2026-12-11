import Foundation
import Testing
@testable import EscribaCore

extension Golden {
    /// Transcribes the English conversation, checks every subtitle cue against the real word timestamps, and writes each
    /// format into the temporary directory so external tools can parse them (`ffprobe -count_packets transcript.srt`).
    @Suite struct Export {
        @Test func realTranscriptExportsCuesThatLineUpWithItsWords() async throws {
            let fixture = try GoldenAudio.fixture("conversation-en")
            let transcript = try await FileTranscription(transcriber: try await GoldenAudio.transcriber(), diarizer: try await GoldenAudio.diarizer())
                .run(fixture.audio, language: fixture.language)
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
}
