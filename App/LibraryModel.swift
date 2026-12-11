import AppKit
import EscribaCore
import Observation
import os
import UniformTypeIdentifiers

/// The Library as the app shows it, and the one File Transcription that may be running (the Queue is #6).
@MainActor @Observable
final class LibraryModel {
    enum Activity: Equatable {
        case idle
        /// Downloading the diarization models, on the first File Transcription only, or loading them.
        case preparingSpeakerModels(fileName: String, progress: Double)
        case transcribing(fileName: String, progress: Double)

        var fileName: String? {
            switch self {
            case .idle: nil
            case .preparingSpeakerModels(let fileName, _), .transcribing(let fileName, _): fileName
            }
        }
    }

    private(set) var transcripts: [Transcript] = []
    private(set) var activity: Activity = .idle
    /// The last failure, shown until dismissed.
    var failure: String? {
        didSet { if failure != nil { windowRequests += 1 } }
    }
    /// Bumped to bring the Library window forward, where progress and failures show.
    private(set) var windowRequests = 0
    var selection: Transcript.ID?

    static let supportedTypes: [UTType] = [.audiovisualContent]

    @ObservationIgnored private let model: ModelState
    @ObservationIgnored private let library: Library?
    @ObservationIgnored private let diarizer = FluidAudioDiarizer()
    private static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "library")

    init(model: ModelState) {
        self.model = model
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
    }

    func chooseFile() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.message = "Choose an audio or video file to transcribe."
        panel.prompt = "Transcribe"
        panel.allowedContentTypes = Self.supportedTypes
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        transcribe(url)
    }

    func transcribe(_ url: URL) {
        if let fileName = activity.fileName {
            failure = "Escriba is still transcribing \(fileName). Try again when it finishes."
            return
        }
        guard let library else { return }

        activity = .preparingSpeakerModels(fileName: url.lastPathComponent, progress: 0)
        windowRequests += 1
        Task {
            defer { activity = .idle }
            do {
                guard let transcriber = try await readyTranscriber() else {
                    failure = "The speech model isn't available. Check its status in the menu bar, then try again."
                    return
                }
                try await diarizer.prepare { fraction in
                    Task { @MainActor [weak self] in self?.reportProgress(fraction, for: url, preparing: true) }
                }
                activity = .transcribing(fileName: url.lastPathComponent, progress: 0)
                let transcript = try await FileTranscription(transcriber: transcriber, diarizer: diarizer).run(url) { fraction in
                    Task { @MainActor [weak self] in self?.reportProgress(fraction, for: url, preparing: false) }
                }
                try library.save(transcript)
                transcripts = try library.transcripts()
                selection = transcript.id
                Self.log.info("Transcribed \(url.lastPathComponent, privacy: .public): \(transcript.utterances.count) utterances, \(transcript.speakers.count) speakers")
            } catch is CancellationError {
            } catch {
                Self.log.error("Transcribing \(url.lastPathComponent, privacy: .public) failed: \(error, privacy: .public)")
                failure = error.localizedDescription
            }
        }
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

    /// Waits while the model is still being checked, downloaded or loaded, as it is right after launch.
    private func readyTranscriber() async throws -> (any Transcriber)? {
        while true {
            if let transcriber = model.transcriber { return transcriber }
            switch model.phase {
            case .checking, .downloading, .loading: try await Task.sleep(for: .milliseconds(250))
            case .ready, .notPublished, .failed: return nil
            }
        }
    }

    /// Progress arrives in hops to the main actor, so a late one from preparing can land after transcribing starts.
    private func reportProgress(_ fraction: Double, for url: URL, preparing: Bool) {
        switch activity {
        case .preparingSpeakerModels(let fileName, let progress) where preparing && fileName == url.lastPathComponent && fraction > progress:
            activity = .preparingSpeakerModels(fileName: fileName, progress: fraction)
        case .transcribing(let fileName, let progress) where !preparing && fileName == url.lastPathComponent && fraction > progress:
            activity = .transcribing(fileName: fileName, progress: fraction)
        default:
            break
        }
    }
}
