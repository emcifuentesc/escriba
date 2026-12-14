import AppKit
import EscribaCore
import Observation
import os
import SwiftUI

/// Wires **Dictation** into the app: the hotkey tap, the microphone, the indicator, and the loaded model.
@MainActor @Observable
final class DictationFeature {
    var shortcut: DictationShortcut {
        didSet {
            settings.shortcut = shortcut
            monitor.shortcut = shortcut
        }
    }

    var playsSounds: Bool {
        didSet {
            settings.playsSounds = playsSounds
            sounds.isEnabled = playsSounds
        }
    }

    var vocabulary: DictationVocabulary {
        didSet { settings.vocabulary = vocabulary }
    }

    /// While Settings records a shortcut, the current one stops dictating.
    var isRecordingShortcut = false {
        didSet { monitor.shortcut = isRecordingShortcut ? nil : shortcut }
    }

    @ObservationIgnored private let settings = DictationSettings()
    @ObservationIgnored private let permissions: PermissionCenter
    @ObservationIgnored private let model: ModelState
    @ObservationIgnored private var runner: DictationRunner!
    @ObservationIgnored private var monitor: HotkeyMonitor!
    @ObservationIgnored private let sounds: SystemDictationSounds
    @ObservationIgnored private let simulated: SimulatedCapture?

    var phase: DictationPhase { runner.phase }

    /// The latest inserted Dictations, newest first.
    var history: [String] { runner.history.entries }

    init(permissions: PermissionCenter, model: ModelState, language: LanguageFeature, activity: InteractiveActivity) {
        self.permissions = permissions
        self.model = model
        shortcut = settings.shortcut
        playsSounds = settings.playsSounds
        vocabulary = settings.vocabulary
        sounds = SystemDictationSounds(isEnabled: settings.playsSounds)
        let simulated = Self.simulatedRecording.map { _ in SimulatedCapture() }
        self.simulated = simulated
        runner = DictationRunner(
            capture: simulated ?? MicrophoneCapture(),
            inserter: simulated == nil ? PasteboardTextInserter() : LoggingTextInserter(),
            indicator: ListeningIndicator(),
            sounds: sounds,
            transcriber: { [unowned self] in
                // A simulated Dictation neither records nor pastes, so it needs neither permission.
                self.permissions.missingPermissions(for: .dictation).isEmpty || simulated != nil ? self.model.transcriber : nil
            },
            activeLanguage: { language.active.language },
            vocabulary: { [unowned self] in vocabulary },
            activity: activity
        )
        monitor = HotkeyMonitor(shortcut: shortcut) { [unowned self] event in
            runner.handle(event)
        }
    }

    static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "dictation")

    /// `-SimulateDictation <audio file>` at launch: once the model is loaded, holds the shortcut for the file's length
    /// through the real controller, sounds and menu bar, "records" the file, and logs the text instead of pasting it.
    /// A trial run can dictate without pressing a key, using the microphone, or typing into another app.
    private static let simulatedRecording = UserDefaults.standard.string(forKey: "SimulateDictation").map { URL(filePath: $0) }

    func simulateIfRequested() {
        guard let simulated, let url = Self.simulatedRecording else { return }
        Task {
            do {
                simulated.recording = try await AudioDecoder.decode(url).samples
            } catch {
                Self.log.error("Simulated Dictation: can't read \(url.path, privacy: .public): \(error, privacy: .public)")
                return
            }
            while model.transcriber == nil { try? await Task.sleep(for: .milliseconds(200)) }
            try? await Task.sleep(for: .seconds(2))
            let hold = Duration.seconds(Double(simulated.recording.count) / AudioTrack.sampleRate)
            Self.log.info("Simulated Dictation: holding for \(hold, privacy: .public)")
            runner.handle(.hotkeyDown)
            try? await Task.sleep(for: hold)
            runner.handle(.hotkeyUp)
        }
    }

    /// Installs the hotkey tap once Accessibility is granted; safe to call repeatedly. A trial run never installs it.
    func refresh() {
        guard !TrialRun.isActive, permissions.status(of: .accessibility) == .granted else { return }
        monitor.start()
    }
}

/// Stands in for the microphone during a simulated Dictation.
private final class SimulatedCapture: AudioCapture {
    var recording: [Float] = []

    func start() throws {}

    func stop() -> [Float] {
        recording
    }
}

/// Stands in for pasting during a simulated Dictation.
private struct LoggingTextInserter: TextInserter {
    func insert(_ text: String) {
        DictationFeature.log.info("Simulated Dictation: inserted \(text, privacy: .public)")
    }
}

struct DictationSettingsSection: View {
    @Environment(DictationFeature.self) private var dictation
    @Environment(LanguageFeature.self) private var language

    var body: some View {
        @Bindable var dictation = dictation
        Section("Dictation") {
            ShortcutField(
                label: "Hold to dictate",
                title: dictation.shortcut.title,
                isDefault: dictation.shortcut == .default,
                allowsModifierKey: true,
                taken: [language.shortcut: "switch the language"],
                onRecord: { dictation.shortcut = $0 },
                onReset: { dictation.shortcut = .default }
            )
            Text("Hold the shortcut while you speak, then let go to type the text where your cursor is. Double-tap it to keep listening without holding, and tap once more to finish. It can be a modifier key on its own, like Right ⌘ or fn, or a key with ⌘, ⌃ or ⌥, like ⌃⌥Space.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Play sounds", isOn: $dictation.playsSounds)
            Text("A quiet tink when listening starts, a pop when it stops, and a low tone if Dictation fails.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// The latest Dictations in the menu bar; choosing one copies it.
struct RecentDictationsMenu: View {
    @Environment(DictationFeature.self) private var dictation

    var body: some View {
        Menu("Recent Dictations") {
            if dictation.history.isEmpty {
                Text("No Dictations yet")
            }
            ForEach(Array(dictation.history.enumerated()), id: \.offset) { _, text in
                Button(text.count > 60 ? text.prefix(60) + "…" : text) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
        }
    }
}
