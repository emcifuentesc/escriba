import AVFoundation
import Foundation
import Testing
@testable import EscribaCore

/// What the App Intents rely on: the Transcribe File intent awaits a Queue item, the Transcript query picks from the
/// Library, Start Live Session chooses a Source App, and Export Transcript names its file.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ShortcutsTests {
    static func transcript(_ title: String, at seconds: TimeInterval, stage: Transcript.Stage = .finalized, _ text: String = "") -> Transcript {
        Transcript(
            title: title,
            createdAt: Date(timeIntervalSince1970: seconds),
            language: .english,
            stage: stage,
            speakers: [Speaker(id: 1)],
            utterances: text.isEmpty ? [] : [Utterance(speaker: 1, start: 0, end: 1, text: text, words: [])]
        )
    }

    let standup = transcript("Standup", at: 100, "We shipped the export.")
    let interview = transcript("Entrevista con Ana", at: 300, "¿Cuál es tu canción favorita?")
    let draft = transcript("Planning", at: 500, stage: .draft, "Budget review")

    @Test func transcribingAFileThroughTheQueueReturnsTheDeliveredTranscript() async throws {
        let folder = URL.temporaryDirectory.appending(path: "EscribaCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "Standup.wav")
        try writeTone(to: url, seconds: 2, format: kAudioFormatLinearPCM)
        let kept = Delivered()
        let queue = Queue(activity: InteractiveActivity()) { kept.titles.append($0.title) }

        let item = queue.enqueue(url.lastPathComponent) { report, checkpoint in
            try await FileTranscription(transcriber: WordSampleTranscriber(), diarizer: OneVoiceDiarizer())
                .run(url, progress: { report(.finalizing, $0) }, checkpoint: checkpoint)
        }
        let transcript = try await queue.result(of: item)

        #expect(transcript.title == "Standup")
        #expect(!transcript.utterances.isEmpty)
        #expect(kept.titles == ["Standup"])
    }

    @Test func pickingByIDsKeepsTheirOrderAndSkipsDeletedTranscripts() {
        let picker = TranscriptPicker([standup, interview])

        #expect(picker.transcripts(for: [interview.id, UUID(), standup.id]).map(\.title) == ["Entrevista con Ana", "Standup"])
    }

    @Test func searchingMatchesTitlesAndTextLikeTheLibraryNewestFirst() {
        let picker = TranscriptPicker([standup, interview, draft])

        #expect(picker.matching("cancion").map(\.title) == ["Entrevista con Ana"])
        #expect(picker.matching("").map(\.title) == ["Planning", "Entrevista con Ana", "Standup"])
        #expect(picker.newestFirst.map(\.title) == ["Planning", "Entrevista con Ana", "Standup"])
    }

    @Test func theLatestIsTheNewestFinalizedTranscriptSkippingDrafts() {
        #expect(TranscriptPicker([standup, draft, interview]).latest?.title == "Entrevista con Ana")
        #expect(TranscriptPicker([draft]).latest == nil)
        #expect(TranscriptPicker([]).latest == nil)
    }

    @Test func aSourceAppIsFoundByBundleIDOrProcessID() {
        let zoom = SourceApp(id: 20, name: "zoom.us", bundleID: "us.zoom.xos", processObjects: [1], isPlaying: false)
        let afplay = SourceApp(id: 40, name: "afplay", bundleID: nil, processObjects: [2], isPlaying: true)
        let apps = [zoom, afplay]

        #expect(SourceAppCatalog.app(zoom.reference, in: apps) == zoom)
        #expect(SourceAppCatalog.app("20", in: apps) == zoom)
        #expect(SourceAppCatalog.app(afplay.reference, in: apps) == afplay)
        #expect(SourceAppCatalog.app("com.apple.Music", in: apps) == nil)
    }

    @Test func withoutANamedSourceAppOnlyTheOneAppPlayingIsChosen() {
        let zoom = SourceApp(id: 20, name: "zoom.us", bundleID: "us.zoom.xos", processObjects: [1], isPlaying: true)
        let music = SourceApp(id: 30, name: "Music", bundleID: "com.apple.Music", processObjects: [2], isPlaying: false)
        let chrome = SourceApp(id: 10, name: "Google Chrome", bundleID: "com.google.Chrome", processObjects: [3], isPlaying: true)

        #expect(SourceAppCatalog.onlyPlaying(in: [zoom, music]) == zoom)
        #expect(SourceAppCatalog.onlyPlaying(in: [zoom, chrome, music]) == nil)
        #expect(SourceAppCatalog.onlyPlaying(in: [music]) == nil)
    }

    @Test func anExportIsNamedAfterTheTitleWithoutPathSeparators() {
        #expect(Exporter.fileName(for: standup, format: .srt) == "Standup.srt")
        #expect(Exporter.fileName(for: Self.transcript("Q3: plan/budget ", at: 0), format: .markdown) == "Q3- plan-budget.md")
        #expect(Exporter.fileName(for: Self.transcript("  ", at: 0), format: .json) == "Transcript.json")
    }
}
