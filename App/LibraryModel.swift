import AppKit
import EscribaCore
import Observation
import SwiftUI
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
    /// The Transcripts selected in the sidebar. Shift-click and Command-click select several.
    var selectedIDs: Set<Transcript.ID> = []
    /// The Transcript shown in the detail pane, when exactly one is selected.
    var selection: Transcript.ID? {
        get { selectedIDs.count == 1 ? selectedIDs.first : nil }
        set { selectedIDs = newValue.map { [$0] } ?? [] }
    }
    var searchText = ""
    /// The Transcripts the search field matches, newest first.
    var visibleTranscripts: [Transcript] { search.results(for: LibraryQuery(searchText), in: transcripts) }
    @ObservationIgnored private let search = LibrarySearch()
    /// Whether the Library window is open and key. When it isn't, a finished File Transcription posts a notification.
    @ObservationIgnored var isWindowActive = false
    /// A re-Finalize that would lose corrections, waiting for the user to accept or cancel.
    private(set) var pendingRefinalization: PendingRefinalization?

    struct PendingRefinalization {
        let prior: Transcript
        let result: Refinalization
        let undoManager: UndoManager?
    }

    @ObservationIgnored private(set) lazy var queue = Queue(activity: activity) { [weak self] transcript in
        try self?.keepFileTranscription(transcript)
    }

    static let supportedTypes: [UTType] = [.audiovisualContent]

    let summaries = SummaryFeature()

    @ObservationIgnored private let model: ModelState
    @ObservationIgnored private let library: Library?
    @ObservationIgnored private let diarizer: FluidAudioDiarizer
    @ObservationIgnored private let activity: InteractiveActivity
    @ObservationIgnored private let notifier = CompletionNotifier()
    nonisolated private static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "library")

    init(model: ModelState, diarizer: FluidAudioDiarizer, activity: InteractiveActivity) {
        self.model = model
        self.diarizer = diarizer
        self.activity = activity
        var library: Library?
        do {
            // `-LibraryStorePath <path>` at launch opens another store, so a trial run never touches the real Library.
            let storeURL = UserDefaults.standard.string(forKey: "LibraryStorePath").map { URL(filePath: $0) }
            library = try Library(storeURL: storeURL ?? Library.defaultStoreURL)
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
        let options = FileTranscriptionOptions()
        let accessory = NSHostingView(rootView: FileTranscriptionOptionsView(options: options))
        accessory.frame.size = accessory.fittingSize
        panel.accessoryView = accessory
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK else { return }
        transcribe(panel.urls, speakerCount: options.speakerCount)
    }

    /// Adds each file to the Queue, in order, looking for `speakerCount` Speakers in each if given, and returns their Queue items. None when the Library couldn't be opened.
    @discardableResult
    func transcribe(_ urls: [URL], speakerCount: Int? = nil) -> [QueueItem.ID] {
        guard library != nil, !urls.isEmpty else { return [] }
        let items = urls.map { url in
            queue.enqueue(url.lastPathComponent) { [model, diarizer] report, checkpoint in
                Self.log.info("Transcribing \(url.lastPathComponent, privacy: .public)")
                do {
                    guard let transcriber = try await model.readyTranscriber() else { throw ModelUnavailable() }
                    try await diarizer.prepare { report(.preparing, $0) }
                    report(.decoding, 0)
                    // FileTranscription reports 0 once decoding is done, then the Finalize pass's progress.
                    return try await FileTranscription(transcriber: transcriber, diarizer: diarizer)
                        .run(url, speakerCount: speakerCount, progress: { report(.finalizing, $0) }, checkpoint: checkpoint)
                } catch {
                    Self.log.error("Transcribing \(url.lastPathComponent, privacy: .public) stopped: \(error, privacy: .public)")
                    throw error
                }
            }
        }
        windowRequests += 1
        return items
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

    /// Keeps each interrupted Live Session in the Library as a Draft Transcript listing only the tracks on disk, and
    /// returns them, newest first. One the Library had no Transcript for appears in it from now on.
    func keepInterruptedLiveSessions(excluding running: Transcript.ID?) -> [Transcript] {
        guard let library else { return [] }
        do {
            let interrupted = try library.interruptedLiveSessions(excluding: running)
            for draft in interrupted { try library.save(draft) }
            transcripts = try library.transcripts()
            return interrupted
        } catch {
            Self.log.error("Looking for interrupted Live Sessions failed: \(error, privacy: .public)")
            failure = "Escriba couldn't look for interrupted Live Sessions: \(error.localizedDescription)"
            return []
        }
    }

    /// The people the user has labeled across the Library.
    var knownVoices: [KnownVoice] { KnownVoice.all(in: transcripts) }

    /// Keeps a Transcript, with Speaker Labels suggested for the Known Voices it has, replacing an earlier version
    /// with the same id, and selects it. A Transcript Finalize just finished is summarized when Settings asks for
    /// that and the model can run.
    func keep(_ transcript: Transcript) throws {
        guard let library else { return }
        let transcript = transcript.suggestingLabels(from: knownVoices)
        try library.save(transcript)
        transcripts = try library.transcripts()
        selection = transcript.id
        if transcript.stage == .finalized, transcript.summary == nil, !transcript.utterances.isEmpty,
           UserDefaults.standard.bool(forKey: SummaryFeature.automaticKey),
           summaries.unavailability(for: transcript) == nil {
            summarize(transcript)
        }
    }

    /// Summarizes the Transcript on the Mac and saves the Summary into whatever the Transcript holds by then.
    func summarize(_ transcript: Transcript) {
        summaries.summarize(transcript) { [weak self] summary in
            guard let self, let current = transcripts.first(where: { $0.id == transcript.id }) else { return }
            var summarized = current
            summarized.summary = summary
            replace(current, with: summarized, actionName: "Summarize", undoManager: nil)
        }
    }

    /// Keeps a Live Session's Draft Transcript as it grows. It is selected when it first appears; later Utterances
    /// update it in place, so they don't pull the selection back while the user reads another Transcript.
    func keepDraft(_ draft: Transcript) throws {
        guard let library else { return }
        try library.save(draft)
        if let index = transcripts.firstIndex(where: { $0.id == draft.id }) {
            transcripts[index] = draft
        } else {
            transcripts = try library.transcripts()
            selection = draft.id
        }
    }

    /// Selects the Transcript and brings the Library window forward.
    func show(_ id: Transcript.ID) {
        selection = id
        windowRequests += 1
    }

    /// Queues a Finalize pass over the Transcript's audio, in `language`, looking for `speakerCount` Speakers besides
    /// Me, or as many as diarization hears when nil. When it finishes, the corrections the
    /// Transcript has by then are carried over; if some can't be, nothing changes until the user accepts losing them.
    func refinalize(_ transcript: Transcript, language: Language, speakerCount: Int?, undoManager: UndoManager?) {
        guard let library, case .available(let url) = audioSource(for: transcript.id) else {
            failure = "The audio of \(transcript.title) is missing, so it can't be re-Finalized."
            return
        }
        let folder = library.folder(for: transcript.id)
        var prior = transcript
        prior.speakerCount = speakerCount
        queue.enqueue(transcript.title, work: { [model, prior, diarizer] report, checkpoint in
            guard let transcriber = try await model.readyTranscriber() else { throw ModelUnavailable() }
            try await diarizer.prepare { report(.preparing, $0) }
            report(.decoding, 0)
            // A Live Session plays its mix but Finalizes from its separate tracks, so Me stays Me.
            let tracks = transcript.libraryTracks.isEmpty
                ? [try await AudioDecoder.decode(url)]
                : try await LiveSessionFinalizer.tracks(of: transcript, in: folder)
            return try await Finalizer(transcriber: transcriber, diarizer: diarizer)
                .finalize(
                    tracks: tracks,
                    language: language,
                    prior: prior,
                    progress: { report(.finalizing, $0) },
                    checkpoint: checkpoint
                )
        }, deliver: { [weak self] fresh in
            self?.carryCorrections(to: fresh, undoManager: undoManager)
        })
        windowRequests += 1
    }

    private func carryCorrections(to fresh: Transcript, undoManager: UndoManager?) {
        guard let current = transcripts.first(where: { $0.id == fresh.id }) else { return }
        let carried = Refinalization(carryingOver: current, to: fresh)
        let result = Refinalization(transcript: carried.transcript.suggestingLabels(from: knownVoices), lost: carried.lost)
        Self.log.info("Re-Finalized a Transcript: \(result.transcript.speakers.count) speakers, \(result.lost.count) corrections lost")
        if result.lost.isEmpty {
            replace(current, with: result.transcript, actionName: "Re-Finalize", undoManager: undoManager)
        } else {
            selection = current.id
            pendingRefinalization = PendingRefinalization(prior: current, result: result, undoManager: undoManager)
        }
    }

    /// Keeps the re-Finalized Transcript despite the corrections it loses, or drops it when `accept` is false.
    func resolvePendingRefinalization(accept: Bool) {
        guard let pending = pendingRefinalization else { return }
        pendingRefinalization = nil
        guard accept else { return }
        guard transcripts.first(where: { $0.id == pending.prior.id }) == pending.prior else {
            failure = "\(pending.prior.title) changed while Escriba was asking, so it was left as it is. Re-Finalize it again."
            return
        }
        replace(pending.prior, with: pending.result.transcript, actionName: "Re-Finalize", undoManager: pending.undoManager)
    }

    /// Saves a corrected Transcript in place of `old`, undoably.
    func replace(_ old: Transcript, with new: Transcript, actionName: String, undoManager: UndoManager?) {
        guard let library else { return }
        do {
            try library.save(new)
            transcripts = try library.transcripts()
        } catch {
            Self.log.error("Saving a corrected Transcript failed: \(error, privacy: .public)")
            failure = "Escriba couldn't save the change to \(old.title): \(error.localizedDescription)"
            return
        }
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.replace(new, with: old, actionName: actionName, undoManager: undoManager)
            }
        }
        undoManager?.setActionName(actionName)
    }

    /// Forgets these Known Voices: their Speakers keep their labels, but Escriba stops suggesting them.
    func forgetVoices(_ labels: Set<String>) {
        guard let library else { return }
        do {
            try library.forgetVoices(labels)
            transcripts = try library.transcripts()
        } catch {
            Self.log.error("Forgetting voices failed: \(error, privacy: .public)")
            failure = "Escriba couldn't forget those voices: \(error.localizedDescription)"
        }
    }

    func rename(_ id: Transcript.ID, to title: String) {
        guard let library else { return }
        do {
            guard let title = try library.rename(id, to: title),
                  let index = transcripts.firstIndex(where: { $0.id == id }) else { return }
            transcripts[index].title = title
        } catch {
            failure = "Escriba couldn't rename the Transcript: \(error.localizedDescription)"
        }
    }

    func delete(_ id: Transcript.ID) {
        delete([id])
    }

    func delete(_ ids: Set<Transcript.ID>) {
        guard let library else { return }
        var failures: [any Error] = []
        for id in ids {
            summaries.cancel(id)
            do { try library.delete(id) } catch { failures.append(error) }
        }
        selectedIDs.subtract(ids)
        guard let error = failures.last else {
            transcripts.removeAll { ids.contains($0.id) }
            return
        }
        // A record may be gone even though its audio folder couldn't be removed.
        transcripts = (try? library.transcripts()) ?? transcripts
        let what = failures.count == 1 ? "a Transcript" : "\(failures.count) Transcripts"
        failure = "Escriba couldn't delete \(what): \(error.localizedDescription)"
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
        panel.nameFieldStringValue = Exporter.fileName(for: transcript, format: format)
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

    /// Writes the Transcript as a note in the Vault Target, asking first if a note is already there, then opens it in
    /// Obsidian, or in Finder when Obsidian isn't installed or the folder isn't a vault.
    func sendToObsidian(_ transcript: Transcript) {
        let settings = ObsidianSettings()
        guard let target = settings.vaultTarget else {
            failure = "Choose a vault in Settings › Obsidian, then send \(transcript.title) again."
            return
        }
        let destination = target.destination(for: transcript)
        if case .existing(let url) = destination, !confirmReplacing(url) { return }
        let note = ObsidianNote.render(transcript, source: ObsidianNote.Source(of: transcript), wikilinks: settings.wikilinks)
        do {
            try target.write(note, to: destination)
            Self.log.info("Sent a Transcript to Obsidian at \(destination.url.path, privacy: .private)")
        } catch {
            Self.log.error("Sending to Obsidian failed: \(error, privacy: .public)")
            failure = "Escriba couldn't write \(transcript.title) to \(target.folder.path): \(error.localizedDescription)"
            return
        }
        guard settings.opensNote else { return }
        let openURL = target.openURL(for: destination.url)
        if target.isObsidianVault, NSWorkspace.shared.urlForApplication(toOpen: openURL) != nil {
            NSWorkspace.shared.open(openURL)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([destination.url])
        }
    }

    private func confirmReplacing(_ note: URL) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Replace “\(note.lastPathComponent)”?"
        alert.informativeText = "The note is already in your vault. Replacing it discards any changes you made to it in Obsidian."
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        // Replacing takes a click, so a Return meant for another window can't do it.
        alert.buttons[0].keyEquivalent = ""
        return alert.runModal() == .alertFirstButtonReturn
    }
}

struct ModelUnavailable: LocalizedError {
    var errorDescription: String? {
        "The speech model isn't available. Check its status in the menu bar, then try again."
    }
}
