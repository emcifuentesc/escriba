import AppKit
import EscribaCore
import Observation
import SwiftUI

/// Wires **Dictation** into the app: the hotkey tap, the microphone, the indicator, and the loaded model.
@MainActor @Observable
final class DictationFeature {
    var hotkey: DictationHotkey {
        didSet {
            settings.hotkey = hotkey
            monitor.hotkey = hotkey
        }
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
        hotkey = settings.hotkey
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
        monitor = HotkeyMonitor(hotkey: hotkey) { [unowned self] event in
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

    var body: some View {
        @Bindable var dictation = dictation
        Section("Dictation") {
            Picker("Hold to dictate", selection: $dictation.hotkey) {
                ForEach(DictationHotkey.allCases, id: \.self) { hotkey in
                    Text(hotkey.title).tag(hotkey)
                }
            }
            Text("Hold the key while you speak, then let go to type the text where your cursor is. Double-tap it to keep listening without holding, and tap once more to finish.")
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

extension DictationHotkey {
    var title: String {
        switch self {
        case .rightOption: "Right Option (⌥)"
        case .leftOption: "Left Option (⌥)"
        case .rightCommand: "Right Command (⌘)"
        case .rightControl: "Right Control (⌃)"
        case .rightShift: "Right Shift (⇧)"
        case .function: "Fn"
        }
    }
}
