import AppKit
import EscribaCore
import Observation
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

    /// While Settings records a shortcut, the current one stops dictating.
    var isRecordingShortcut = false {
        didSet { monitor.shortcut = isRecordingShortcut ? nil : shortcut }
    }

    @ObservationIgnored private let settings = DictationSettings()
    @ObservationIgnored private let permissions: PermissionCenter
    @ObservationIgnored private let model: ModelState
    @ObservationIgnored private var runner: DictationRunner!
    @ObservationIgnored private var monitor: HotkeyMonitor!

    /// The latest inserted Dictations, newest first.
    var history: [String] { runner.history.entries }

    init(permissions: PermissionCenter, model: ModelState, language: LanguageFeature, activity: InteractiveActivity) {
        self.permissions = permissions
        self.model = model
        shortcut = settings.shortcut
        runner = DictationRunner(
            capture: MicrophoneCapture(),
            inserter: PasteboardTextInserter(),
            indicator: ListeningIndicator(),
            transcriber: { [unowned self] in
                self.permissions.missingPermissions(for: .dictation).isEmpty ? self.model.transcriber : nil
            },
            activeLanguage: { language.active.language },
            activity: activity
        )
        monitor = HotkeyMonitor(shortcut: shortcut) { [unowned self] event in
            runner.handle(event)
        }
    }

    /// Installs the hotkey tap once Accessibility is granted; safe to call repeatedly.
    func refresh() {
        guard permissions.status(of: .accessibility) == .granted else { return }
        monitor.start()
    }
}

struct DictationSettingsSection: View {
    @Environment(DictationFeature.self) private var dictation
    @Environment(LanguageFeature.self) private var language

    var body: some View {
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
            Text("Hold the shortcut while you speak, then let go to type the text where your cursor is. Double-tap it to keep listening without holding, and tap once more to finish. It can be a modifier key on its own, like Right ⌥ or fn, or a key with ⌘, ⌃ or ⌥, like ⌃⌥Space.")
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
