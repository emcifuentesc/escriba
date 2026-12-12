import AppKit
import EscribaCore
import SwiftUI

/// A Settings field that records a shortcut: click it, press the shortcut, and it shows its symbols. Escape cancels;
/// the clear button goes back to the default. Inline text explains a rejected shortcut.
struct ShortcutField: View {
    let label: String
    let title: String
    let isDefault: Bool
    /// Only the Dictation shortcut can be a modifier key on its own.
    let allowsModifierKey: Bool
    let taken: [KeyCombination: String]
    let onRecord: (DictationShortcut) -> Void
    let onReset: () -> Void

    @Environment(DictationFeature.self) private var dictation
    @Environment(LanguageFeature.self) private var language
    @State private var recording: Recording?
    @State private var rejection: ShortcutRejection?

    var body: some View {
        LabeledContent(label) {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 4) {
                    Button(recording == nil ? title : "Press a shortcut…") {
                        recording == nil ? startRecording() : stopRecording()
                    }
                    .frame(minWidth: 120)
                    .accessibilityHint("Click, then press the new shortcut. Escape cancels.")
                    if !isDefault, recording == nil {
                        Button("Reset to default", systemImage: "xmark.circle.fill") {
                            rejection = nil
                            onReset()
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                }
                if let rejection {
                    Text(rejection.message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onDisappear(perform: stopRecording)
    }

    private func startRecording() {
        rejection = nil
        // Both global shortcuts stand down, so pressing one here records it instead of dictating or switching.
        dictation.isRecordingShortcut = true
        language.isRecordingShortcut = true
        var recorder = ShortcutRecorder(allowsModifierKey: allowsModifierKey, taken: taken)
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
            switch recorder.handle(KeyEvent(event)) {
            case .recorded(let shortcut):
                onRecord(shortcut)
                stopRecording()
            case .rejected(let reason):
                rejection = reason
            case .cancelled:
                stopRecording()
            case nil:
                break
            }
            return nil
        }
        recording = Recording(monitor: monitor)
    }

    private func stopRecording() {
        guard let recording else { return }
        recording.monitor.map(NSEvent.removeMonitor)
        self.recording = nil
        dictation.isRecordingShortcut = false
        language.isRecordingShortcut = false
    }

    private struct Recording {
        let monitor: Any?
    }
}

extension KeyEvent {
    init(_ event: NSEvent) {
        let flags = UInt64(event.modifierFlags.rawValue)
        switch event.type {
        case .keyDown: self = .keyDown(keyCode: event.keyCode, flags: flags, isRepeat: event.isARepeat)
        case .keyUp: self = .keyUp(keyCode: event.keyCode, flags: flags)
        default: self = .flagsChanged(keyCode: event.keyCode, flags: flags)
        }
    }
}
