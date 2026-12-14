import EscribaCore
import Observation
import os
import SwiftUI

/// The **Language Set** and **Active Language**: the hotkey that cycles it, the toast, and its menu bar and Settings UI.
@MainActor @Observable
final class LanguageFeature {
    var active: ActiveLanguage {
        didSet { settings.active = active }
    }

    var shortcut: KeyCombination {
        didSet {
            settings.shortcut = shortcut
            monitor.shortcut = shortcut
        }
    }

    /// While Settings records a shortcut, the current one stops switching the language.
    var isRecordingShortcut = false {
        didSet { monitor.shortcut = isRecordingShortcut ? nil : shortcut }
    }

    @ObservationIgnored private let settings = LanguageSettings()
    @ObservationIgnored private let toast = FloatingPill(heightAboveDock: 120)
    @ObservationIgnored private var hidingToast: Task<Void, Never>?
    @ObservationIgnored private var monitor: LanguageHotkeyMonitor!

    init() {
        active = settings.active
        shortcut = settings.shortcut
        monitor = LanguageHotkeyMonitor(shortcut: shortcut) { [unowned self] in
            cycle()
        }
    }

    func start() {
        guard !TrialRun.isActive else { return }
        if !monitor.start() {
            Logger(subsystem: "com.emcifuentesc.Escriba", category: "language")
                .error("The language shortcut \(self.shortcut.title, privacy: .public) is taken by another app")
        }
    }

    func cycle() {
        active = active.next()
        toast.show(Label(active.language.name, systemImage: "globe"))
        hidingToast?.cancel()
        hidingToast = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            toast.hide()
        }
    }

    func setIncluded(_ language: Language, _ included: Bool) {
        let set = included ? active.set.inserting(language) : active.set.removing(language)
        if let set {
            active = active.with(set)
        }
    }
}

extension Language {
    var name: String {
        switch self {
        case .auto: "Auto"
        default: Locale.current.localizedString(forLanguageCode: rawValue).map { $0.capitalized(with: .current) } ?? rawValue
        }
    }

    /// Short enough for the menu bar.
    var code: String {
        self == .auto ? "Auto" : rawValue.uppercased()
    }
}

/// The menu bar icon swaps while **Dictation** listens and transcribes. Only static symbols, swapped when the phase
/// changes: anything that updates itself in a menu bar label relays out the status item forever (#57).
struct MenuBarLabel: View {
    @Environment(LanguageFeature.self) private var language
    @Environment(DictationFeature.self) private var dictation

    var body: some View {
        HStack {
            switch dictation.phase {
            case .idle:
                Image(systemName: "waveform")
            case .listening:
                Image(systemName: "mic.fill")
                    .accessibilityLabel("Dictation is listening")
            case .transcribing:
                Image(systemName: "ellipsis.circle")
                    .accessibilityLabel("Dictation is transcribing")
            }
            Text(language.active.language.code)
        }
    }
}

/// The direct **Active Language** picker in the menu bar menu.
struct ActiveLanguagePicker: View {
    @Environment(LanguageFeature.self) private var language

    var body: some View {
        Picker("Dictation Language", selection: Binding(
            get: { language.active.language },
            set: { language.active = ActiveLanguage($0, in: language.active.set) }
        )) {
            ForEach(language.active.set.members, id: \.self) { member in
                Text(member.name).tag(member)
            }
        }
    }
}

struct LanguageSettingsSection: View {
    @Environment(LanguageFeature.self) private var language
    @Environment(DictationFeature.self) private var dictation

    var body: some View {
        Section("Dictation Languages") {
            ForEach(Language.allCases, id: \.self) { member in
                let included = language.active.set.contains(member)
                Toggle(member.name, isOn: Binding(
                    get: { included },
                    set: { language.setIncluded(member, $0) }
                ))
                .disabled(included && language.active.set.members.count == 1)
            }
            ShortcutField(
                label: "Switch language",
                title: language.shortcut.title,
                isDefault: language.shortcut == .languageCycleDefault,
                allowsModifierKey: false,
                taken: dictation.shortcut.combination.map { [$0: "dictate"] } ?? [:],
                onRecord: { if let combination = $0.combination { language.shortcut = combination } },
                onReset: { language.shortcut = .languageCycleDefault }
            )
            Text("Dictation uses the Active Language shown in the menu bar. The shortcut cycles through the languages you turn on here. Auto lets the model detect the language.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
