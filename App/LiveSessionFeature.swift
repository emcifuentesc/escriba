import AppKit
import EscribaCore
import Observation
import os
import SwiftUI

/// Wires the **Live Session** into the app: starting one on a Source App, pausing it, the menu bar indicator, the
/// speakers and silence warnings, Finalize when it stops, and recovering one that was interrupted.
@MainActor @Observable
final class LiveSessionFeature: LiveSessionHost {
    var silenceTimeoutMinutes: Int {
        didSet { settings.silenceTimeoutMinutes = silenceTimeoutMinutes }
    }

    /// When the session stops unless there is sound or the user keeps it; nil without a silence warning.
    private(set) var silenceWarningUntil: Date?
    /// The microphone sends no audio while the session records.
    private(set) var microphoneStalled = false

    let permissions: PermissionCenter
    @ObservationIgnored private(set) lazy var runner = LiveSessionRunner(host: self, activity: activity)
    @ObservationIgnored private let settings = LiveSessionSettings()
    @ObservationIgnored private let model: ModelState
    @ObservationIgnored private let library: LibraryModel
    @ObservationIgnored private let diarizer: FluidAudioDiarizer
    @ObservationIgnored private let warningPill = FloatingPill(heightAboveDock: 60, clickable: true)
    @ObservationIgnored private let speakersPill = FloatingPill(heightAboveDock: 60, clickable: true)
    @ObservationIgnored private let microphonePill = FloatingPill(heightAboveDock: 100, clickable: true)
    @ObservationIgnored private var hidingSpeakersWarning: Task<Void, Never>?
    @ObservationIgnored private let activity: InteractiveActivity
    private static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "live-session")

    @ObservationIgnored private let voiceActivity = SileroVoiceActivity()

    init(
        permissions: PermissionCenter,
        model: ModelState,
        library: LibraryModel,
        diarizer: FluidAudioDiarizer,
        activity: InteractiveActivity
    ) {
        self.permissions = permissions
        self.model = model
        self.library = library
        self.diarizer = diarizer
        self.activity = activity
        silenceTimeoutMinutes = settings.silenceTimeoutMinutes
    }

    var state: LiveSessionState { runner.session.state }
    /// The Transcript the running session records into, from Start until Finalize ends, or the one being recovered;
    /// nil when idle.
    var transcriptID: Transcript.ID? { runner.recording?.id ?? runner.recovering?.id }
    var missingPermissions: [Permission] { permissions.missingPermissions(for: .liveSession) }

    func start(_ sourceApp: SourceApp, language: Language, speakerCount: Int? = nil) throws {
        guard state == .idle else { throw LiveSessionFeatureError.busy }
        permissions.refresh()
        guard missingPermissions.isEmpty else { throw LiveSessionFeatureError.missingPermissions(missingPermissions) }
        let id = UUID()
        guard let folder = library.liveSessionFolder(for: id) else { throw LiveSessionFeatureError.noLibrary }
        try runner.start(
            id: id,
            sourceApp: sourceApp,
            language: language,
            speakerCount: speakerCount,
            folder: folder,
            silenceTimeout: .seconds(silenceTimeoutMinutes * 60),
            drafting: Drafting(voiceActivity: voiceActivity) { [model] in try await model.readyTranscriber() }
        )
        if AudioOutputRoute.current() == .builtInSpeakers { showSpeakersWarning() }
    }

    /// On the Mac's speakers the microphone hears the Source App. Echo is kept off Me either way, so this only
    /// suggests headphones, for a while, without stopping anything.
    private func showSpeakersWarning() {
        speakersPill.show(SpeakersWarning { [weak self] in self?.hideSpeakersWarning() })
        hidingSpeakersWarning?.cancel()
        hidingSpeakersWarning = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.hideSpeakersWarning()
        }
    }

    private func hideSpeakersWarning() {
        hidingSpeakersWarning?.cancel()
        speakersPill.hide()
    }

    /// Offers to recover every interrupted Live Session: keeps each in the Library as a Draft Transcript, whose view
    /// offers Recover and Discard, and shows the newest, which it returns.
    @discardableResult
    func offerRecovery() -> Transcript? {
        guard let newest = library.keepInterruptedLiveSessions(excluding: transcriptID).first else { return nil }
        Self.log.info("Offering to recover an interrupted Live Session")
        library.show(newest.id)
        return newest
    }

    /// Finalizes an interrupted Live Session from what it left on disk. Does nothing while another session runs.
    func recover(_ draft: Transcript) {
        guard state == .idle, let folder = library.liveSessionFolder(for: draft.id) else { return }
        runner.recover(draft, folder: folder)
    }

    func pause() { runner.pause() }
    func resume() { runner.resume() }
    func stop() { runner.stop() }
    func keepRecording() { runner.keepRecording() }

    func showSilenceWarning(until: Date) {
        hideSpeakersWarning()
        silenceWarningUntil = until
        let minutes = Int(runner.session.silenceTimeout.components.seconds / 60)
        warningPill.show(SilenceWarning(until: until, minutes: minutes) { [weak self] in self?.keepRecording() })
    }

    func hideSilenceWarning() {
        silenceWarningUntil = nil
        warningPill.hide()
    }

    func showMicrophoneWarning() {
        microphoneStalled = true
        microphonePill.show(MicrophoneWarning { [weak self] in self?.microphonePill.hide() })
    }

    func hideMicrophoneWarning() {
        microphoneStalled = false
        microphonePill.hide()
    }

    func keepDraft(_ draft: Transcript, latency: Duration?) {
        do {
            try library.keepDraft(draft)
        } catch {
            Self.log.error("Saving the Draft Transcript failed: \(error, privacy: .public)")
        }
    }

    func finalize(_ recorded: Transcript, folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        // Kept before Finalize, so the tracks stay in the Library even if Finalize fails.
        try library.keep(recorded)
        guard let transcriber = try await model.readyTranscriber() else { throw LiveSessionFeatureError.noModel }
        try await diarizer.prepare()
        let transcript = try await LiveSessionFinalizer(transcriber: transcriber, diarizer: diarizer)
            .run(recorded, folder: folder, progress: progress)
        try library.keep(transcript)
        Self.log.info("Live Session finalized: \(transcript.utterances.count) utterances, \(transcript.speakers.count) speakers")
    }

    func failed(_ error: any Error) {
        library.failure = (error as? LiveSessionFeatureError)?.errorDescription
            ?? "The Live Session ran into a problem: \(error.localizedDescription)"
    }
}

enum LiveSessionFeatureError: LocalizedError {
    case busy
    case missingPermissions([Permission])
    case noLibrary
    case noModel

    var errorDescription: String? {
        switch self {
        case .busy: "A Live Session is already running or finalizing."
        case .missingPermissions(let missing): "A Live Session needs \(missing.map(\.title).formatted(.list(type: .and)))."
        case .noLibrary: "Escriba can't open its Library, so it has nowhere to keep the recording."
        case .noModel: "The Live Session was saved, but the speech model isn't available to Finalize it."
        }
    }
}

/// The floating suggestion to use headphones when a Live Session starts on the Mac's speakers; clicking it dismisses it.
private struct SpeakersWarning: View {
    let dismiss: () -> Void

    var body: some View {
        Button(action: dismiss) {
            HStack(spacing: 6) {
                Image(systemName: "headphones")
                Text("Sound is playing through the Mac's speakers. Headphones keep other voices out of your microphone.")
            }
        }
        .buttonStyle(.plain)
    }
}

/// The floating warning while the microphone sends no audio; clicking it dismisses it. The menu keeps saying so.
private struct MicrophoneWarning: View {
    let dismiss: () -> Void

    var body: some View {
        Button(action: dismiss) {
            HStack(spacing: 6) {
                Image(systemName: "mic.slash.fill")
                Text("Your microphone isn't sending audio, so only the Source App is recorded. Check the input in Sound settings.")
            }
        }
        .buttonStyle(.plain)
    }
}

/// The floating warning before a silent Live Session stops; clicking it keeps recording.
private struct SilenceWarning: View {
    let until: Date
    let minutes: Int
    let keepRecording: () -> Void

    var body: some View {
        Button(action: keepRecording) {
            HStack(spacing: 6) {
                Image(systemName: "speaker.slash.fill")
                Text("No sound for \(minutes) min. Stopping in \(Text(timerInterval: .now...until, countsDown: true).monospacedDigit()).")
                Text("Keep Recording").bold()
            }
        }
        .buttonStyle(.plain)
    }
}

/// The Live Session items of the menu bar menu.
struct LiveSessionMenu: View {
    @Environment(LiveSessionFeature.self) private var liveSession
    @Environment(LibraryModel.self) private var library
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let recording = liveSession.runner.recording
        let name = recording?.sourceApp.name ?? liveSession.runner.recovering?.title ?? ""
        switch liveSession.state {
        case .idle:
            Button("Start Live Session…") {
                openWindow(id: LiveSessionWindow.windowID)
                NSApp.activate()
            }
        case .recording(_, _, let silence):
            Text("Recording \(name) in \(recording?.language.name ?? "")")
            if liveSession.microphoneStalled {
                Label("Your microphone isn't sending audio", systemImage: "mic.slash.fill")
            }
            if case .warning = silence {
                Button("Keep Recording") { liveSession.keepRecording() }
            }
            showDraft
            Button("Pause Live Session") { liveSession.pause() }
            Button("Stop Live Session") { liveSession.stop() }
        case .paused:
            Text("Paused \(name)")
            showDraft
            Button("Resume Live Session") { liveSession.resume() }
            Button("Stop Live Session") { liveSession.stop() }
        case .stopping:
            Text("Stopping \(name)…")
        case .finalizing(let progress):
            Text("Finalizing \(name)… \(Int(progress * 100))%")
        }
    }

    @ViewBuilder
    private var showDraft: some View {
        if let id = liveSession.transcriptID {
            Button("Show Draft Transcript") { library.show(id) }
        }
    }
}

/// The menu bar label, which turns into a Live Session indicator: recorded time, paused, the silence countdown, and
/// Finalize.
struct LiveSessionMenuBarLabel: View {
    @Environment(LiveSessionFeature.self) private var liveSession

    var body: some View {
        let recorded = liveSession.runner.session.recorded(at: .now)
        switch liveSession.state {
        case .idle:
            MenuBarLabel()
        case .recording:
            if let until = liveSession.silenceWarningUntil {
                HStack {
                    Image(systemName: "speaker.slash.fill")
                    Text(clock(.seconds(max(0, until.timeIntervalSinceNow).rounded(.up))))
                        .monospacedDigit()
                }
                .accessibilityLabel("The silent Live Session is about to stop")
            } else {
                HStack {
                    Image(systemName: "record.circle.fill")
                    Text(clock(recorded))
                        .monospacedDigit()
                }
                .accessibilityLabel("Recording a Live Session")
            }
        case .paused:
            HStack {
                Image(systemName: "pause.circle.fill")
                Text(clock(recorded))
                    .monospacedDigit()
            }
            .accessibilityLabel("Live Session paused")
        case .stopping, .finalizing:
            HStack {
                Image(systemName: "ellipsis.circle")
                Text("Finalizing")
            }
        }
    }

    /// Whole seconds, so the clock never skips one when a tick lands just past half a second.
    private func clock(_ duration: Duration) -> String {
        let seconds = Duration.seconds(duration.components.seconds)
        return seconds.formatted(.time(pattern: seconds >= .seconds(3600) ? .hourMinuteSecond : .minuteSecond))
    }
}

struct LiveSessionSettingsSection: View {
    @Environment(LiveSessionFeature.self) private var liveSession

    var body: some View {
        @Bindable var liveSession = liveSession
        Section("Live Session") {
            Picker("Stop after silence", selection: $liveSession.silenceTimeoutMinutes) {
                ForEach(LiveSessionSettings.silenceTimeoutChoices, id: \.self) { minutes in
                    Text("\(minutes) min").tag(minutes)
                }
            }
            Text("When neither the Source App nor your microphone makes a sound for this long, Escriba warns you, then stops and Finalizes the session \(LiveSession.defaultSilenceGrace.components.seconds) seconds later unless there's sound or you click Keep Recording. Applies to the next Live Session.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
