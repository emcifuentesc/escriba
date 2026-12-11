import AppKit
import EscribaCore
import Observation
import os
import UniformTypeIdentifiers

/// The Library as the app shows it, and the Queue of File Transcriptions feeding it.
@MainActor @Observable
final class LibraryModel {
    private(set) var transcripts: [Transcript] = []
    /// The last failure, shown until dismissed.
    var failure: String? {
        didSet { if failure != nil { windowRequests += 1 } }
    }
    /// Bumped to bring the Library window forward, where the Queue and failures show.
    private(set) var windowRequests = 0
    var selection: Transcript.ID?
    /// Whether the Library window is open and key. When it isn't, a finished File Transcription posts a notification.
    @ObservationIgnored var isWindowActive = false

    @ObservationIgnored private(set) lazy var queue = Queue { [weak self] transcript in try self?.keepFileTranscription(transcript) }

    static let supportedTypes: [UTType] = [.audiovisualContent]

    @ObservationIgnored private let model: ModelState
    @ObservationIgnored private let library: Library?
    @ObservationIgnored private let diarizer: FluidAudioDiarizer
    @ObservationIgnored private let notifier = CompletionNotifier()
    nonisolated private static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "library")

    init(model: ModelState, diarizer: FluidAudioDiarizer) {
        self.model = model
        self.diarizer = diarizer
        var library: Library?
        do {
            library = try Library(storeURL: Library.defaultStoreURL)
            let loaded = try library?.transcripts() ?? []
            transcripts = loaded
            Self.log.info("Library opened with \(loaded.count) transcripts")
        } catch {
            Self.log.error("Can't open the Library: \(error, privacy: .public)")
            failure = "Escriba can't open its Library: \(error.localizedDescription)"
        }
        self.library = library
        notifier.onOpen = { [weak self] id in
            self?.selection = id
            self?.windowRequests += 1
        }
    }

    func chooseFile() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.message = "Choose audio or video files to transcribe."
        panel.prompt = "Transcribe"
        panel.allowedContentTypes = Self.supportedTypes
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        transcribe(panel.urls)
    }

    /// Adds each file to the Queue, in order.
    func transcribe(_ urls: [URL]) {
        guard library != nil, !urls.isEmpty else { return }
        for url in urls {
            queue.enqueue(url.lastPathComponent) { [model, diarizer] report in
                Self.log.info("Transcribing \(url.lastPathComponent, privacy: .public)")
                do {
                    guard let transcriber = try await model.readyTranscriber() else { throw ModelUnavailable() }
                    try await diarizer.prepare { report(.preparing, $0) }
                    report(.decoding, 0)
                    // FileTranscription reports 0 once decoding is done, then the Finalize pass's progress.
                    return try await FileTranscription(transcriber: transcriber, diarizer: diarizer).run(url) {
                        report(.finalizing, $0)
                    }
                } catch {
                    Self.log.error("Transcribing \(url.lastPathComponent, privacy: .public) stopped: \(error, privacy: .public)")
                    throw error
                }
            }
        }
        windowRequests += 1
    }

    private func keepFileTranscription(_ transcript: Transcript) throws {
        try keep(transcript)
        Self.log.info("Transcribed \(transcript.title, privacy: .public): \(transcript.utterances.count) utterances, \(transcript.speakers.count) speakers")
        if !isWindowActive { notifier.notifyFinished(transcript) }
    }

    /// Where a Live Session records; nil when the Library couldn't be opened.
    func liveSessionFolder(for id: Transcript.ID) -> URL? {
        library?.folder(for: id)
    }

    /// Keeps a Live Session's Transcript, replacing an earlier version with the same id, and selects it.
    func keep(_ transcript: Transcript) throws {
        guard let library else { return }
        try library.save(transcript)
        transcripts = try library.transcripts()
        selection = transcript.id
    }

    func delete(_ id: Transcript.ID) {
        guard let library else { return }
        do {
            try library.delete(id)
            transcripts = try library.transcripts()
            if selection == id { selection = nil }
        } catch {
            failure = error.localizedDescription
        }
    }

    func audioSource(for id: Transcript.ID) -> AudioSource {
        do {
            return try library?.audioSource(for: id) ?? .missing
        } catch {
            Self.log.error("Can't find the audio of a Transcript: \(error, privacy: .public)")
            return .missing
        }
    }

    func export(_ transcript: Transcript, as format: ExportFormat) {
        let panel = NSSavePanel()
        panel.title = "Export \(format.displayName)"
        panel.prompt = "Export"
        panel.nameFieldStringValue = "\(Self.fileName(for: transcript.title)).\(format.fileExtension)"
        panel.allowedContentTypes = UTType(filenameExtension: format.fileExtension).map { [$0] } ?? []
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Exporter.export(transcript, format: format).write(to: url, atomically: true, encoding: .utf8)
            Self.log.info("Exported \(format.rawValue, privacy: .public) to \(url.path, privacy: .private)")
        } catch {
            Self.log.error("Exporting \(format.rawValue, privacy: .public) failed: \(error, privacy: .public)")
            failure = "Escriba couldn't export \(transcript.title): \(error.localizedDescription)"
        }
    }

    /// Path separators would make the save panel suggest a folder, so they become dashes.
    private static func fileName(for title: String) -> String {
        let name = title.replacing(/[\/:]/, with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Transcript" : name
    }
}

private struct ModelUnavailable: LocalizedError {
    var errorDescription: String? {
        "The speech model isn't available. Check its status in the menu bar, then try again."
    }
}
