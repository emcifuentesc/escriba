import AppKit
import EscribaCore
import Observation
import os
import SwiftUI

/// Wires the **Live Session** into the app: starting one on a Source App, the menu bar indicator while it records, and
/// Finalize when it stops.
@MainActor @Observable
final class LiveSessionFeature {
    enum Phase {
        case idle
        case recording(LiveSessionRecording)
        case finalizing(title: String, progress: Double)
    }

    private(set) var phase: Phase = .idle

    let permissions: PermissionCenter
    @ObservationIgnored private let model: ModelState
    @ObservationIgnored private let library: LibraryModel
    @ObservationIgnored private let diarizer: FluidAudioDiarizer
    private static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "live-session")

    init(permissions: PermissionCenter, model: ModelState, library: LibraryModel, diarizer: FluidAudioDiarizer) {
        self.permissions = permissions
        self.model = model
        self.library = library
        self.diarizer = diarizer
    }

    var missingPermissions: [Permission] { permissions.missingPermissions(for: .liveSession) }

    func start(_ sourceApp: SourceApp, language: Language) throws {
        guard case .idle = phase else { throw LiveSessionFeatureError.busy }
        permissions.refresh()
        guard missingPermissions.isEmpty else { throw LiveSessionFeatureError.missingPermissions(missingPermissions) }
        let id = UUID()
        guard let folder = library.liveSessionFolder(for: id) else { throw LiveSessionFeatureError.noLibrary }
        do {
            phase = .recording(try LiveSessionRecording(id: id, sourceApp: sourceApp, language: language, folder: folder))
            Self.log.info("Live Session started on \(sourceApp.name, privacy: .public) in \(language.rawValue, privacy: .public)")
        } catch {
            try? FileManager.default.removeItem(at: folder)
            Self.log.error("Live Session failed to start: \(error, privacy: .public)")
            throw error
        }
    }

    func stop() {
        guard case .recording(let recording) = phase else { return }
        phase = .finalizing(title: recording.sourceApp.name, progress: 0)
        Task {
            defer { phase = .idle }
            do {
                // Kept before Finalize, so the tracks stay in the Library even if Finalize fails.
                let recorded = try await recording.stop()
                try library.keep(recorded)
                guard let transcriber = try await model.readyTranscriber() else {
                    library.failure = "The Live Session was saved, but the speech model isn't available to Finalize it."
                    return
                }
                try await diarizer.prepare()
                let transcript = try await LiveSessionFinalizer(transcriber: transcriber, diarizer: diarizer)
                    .run(recorded, folder: recording.folder) { fraction in
                        Task { @MainActor [weak self] in self?.report(fraction) }
                    }
                try library.keep(transcript)
                Self.log.info("Live Session finalized: \(transcript.utterances.count) utterances, \(transcript.speakers.count) speakers")
            } catch {
                Self.log.error("Live Session failed to stop: \(error, privacy: .public)")
                library.failure = "The Live Session couldn't be finalized: \(error.localizedDescription)"
            }
        }
    }

    private func report(_ fraction: Double) {
        guard case .finalizing(let title, let progress) = phase, fraction > progress else { return }
        phase = .finalizing(title: title, progress: fraction)
    }
}

enum LiveSessionFeatureError: LocalizedError {
    case busy
    case missingPermissions([Permission])
    case noLibrary

    var errorDescription: String? {
        switch self {
        case .busy: "A Live Session is already running or finalizing."
        case .missingPermissions(let missing): "A Live Session needs \(missing.map(\.title).formatted(.list(type: .and)))."
        case .noLibrary: "Escriba can't open its Library, so it has nowhere to keep the recording."
        }
    }
}

/// The Live Session items of the menu bar menu.
struct LiveSessionMenu: View {
    @Environment(LiveSessionFeature.self) private var liveSession
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        switch liveSession.phase {
        case .idle:
            Button("Start Live Session…") {
                openWindow(id: LiveSessionWindow.windowID)
                NSApp.activate()
            }
        case .recording(let recording):
            Text("Recording \(recording.sourceApp.name) in \(recording.language.name)")
            Button("Stop Live Session") { liveSession.stop() }
        case .finalizing(let title, let progress):
            Text("Finalizing \(title)… \(Int(progress * 100))%")
        }
    }
}

/// The menu bar label, which turns into a recording indicator for the whole Live Session.
struct LiveSessionMenuBarLabel: View {
    @Environment(LiveSessionFeature.self) private var liveSession

    var body: some View {
        switch liveSession.phase {
        case .idle:
            MenuBarLabel()
        case .recording(let recording):
            HStack {
                Image(systemName: "record.circle.fill")
                Text(recording.startedAt, style: .timer)
                    .monospacedDigit()
            }
            .accessibilityLabel("Recording a Live Session")
        case .finalizing:
            HStack {
                Image(systemName: "waveform.badge.ellipsis")
                Text("Finalizing")
            }
        }
    }
}
