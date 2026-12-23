import AppKit
import EscribaCore
import Sparkle
import SwiftUI

/// The Settings window's tabs. Permissions and Updates live here too, so Escriba has one window for everything it
/// asks of the user.
enum SettingsTab: String, CaseIterable {
    case general, dictation, liveSession, permissions, updates
}

/// Which tab the Settings window shows, so the menu and the Live Session window can open it on Permissions.
@MainActor @Observable
final class SettingsNavigation {
    var tab = SettingsTab(rawValue: UserDefaults.standard.string(forKey: "SettingsTab") ?? "") ?? .general

    func show(_ tab: SettingsTab, with openSettings: OpenSettingsAction) {
        self.tab = tab
        AppSwitcherPresence.open { openSettings() }
    }
}

struct SettingsView: View {
    let permissions: PermissionCenter
    let updater: SPUUpdater
    @Environment(SettingsNavigation.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        TabView(selection: $navigation.tab) {
            Tab("General", systemImage: "gearshape", value: .general) {
                GeneralSettingsTab()
            }
            Tab("Dictation", systemImage: "mic", value: .dictation) {
                Form {
                    DictationSettingsSection()
                    LanguageSettingsSection()
                    DictationVocabularySection()
                }
                .formStyle(.grouped)
                .frame(height: 620)
            }
            Tab("Live Session", systemImage: "record.circle", value: .liveSession) {
                Form {
                    LiveSessionSettingsSection()
                }
                .formStyle(.grouped)
                .fixedSize(horizontal: false, vertical: true)
            }
            Tab("Permissions", systemImage: "lock.shield", value: .permissions) {
                PermissionsSettingsTab(permissions: permissions)
            }
            Tab("Updates", systemImage: "arrow.down.circle", value: .updates) {
                UpdatesSettingsTab(updater: updater)
            }
        }
        .frame(width: 540)
    }
}

private struct GeneralSettingsTab: View {
    @Environment(ModelState.self) private var model
    @State private var choosingFolder = false

    var body: some View {
        Form {
            Section("Model") {
                ModelStatusView(phase: model.phase)
                if case .failed = model.phase {
                    Button("Try Again") { model.provision() }
                }
                ForEach(SpeechModel.allCases, id: \.self) { SpeechModelRow(speechModel: $0) }
                LabeledContent("Custom model folder") {
                    HStack {
                        Text(model.customFolder?.path(percentEncoded: false) ?? "None")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Choose…") { choosingFolder = true }
                        if model.customFolder != nil {
                            Button("Clear") { model.setCustomFolder(nil) }
                        }
                    }
                }
                Text("A folder with a bundle exported by cohere-metal. When set, Escriba uses it instead of the models above.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ObsidianSettingsSection()
            SummarySettingsSection()
            KnownVoicesSettingsSection()
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let folder) = result {
                model.setCustomFolder(folder)
            }
        }
    }
}

private struct UpdatesSettingsTab: View {
    let updater: SPUUpdater
    @State private var checksAutomatically: Bool
    @State private var lastChecked: Date?

    init(updater: SPUUpdater) {
        self.updater = updater
        _checksAutomatically = State(initialValue: updater.automaticallyChecksForUpdates)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: Self.version)
                Toggle("Check for updates automatically", isOn: $checksAutomatically)
                    .onChange(of: checksAutomatically) { updater.automaticallyChecksForUpdates = $1 }
                LabeledContent("Last checked") {
                    Text(lastChecked.map { $0.formatted(.relative(presentation: .named)) } ?? "Never")
                }
                HStack {
                    Spacer()
                    CheckForUpdatesButton(updater: updater)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(updater.publisher(for: \.lastUpdateCheckDate)) { lastChecked = $0 }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
    }
}

struct ModelStatusView: View {
    let phase: ModelState.Phase

    var body: some View {
        switch phase {
        case .checking:
            Label("Checking the model…", systemImage: "magnifyingglass")
        case .downloading(let percent):
            ProgressView(value: Double(percent), total: 100) {
                Text("Downloading the model… \(percent)%")
            }
        case .loading:
            Label("Loading the model…", systemImage: "hourglass")
        case .ready:
            Label("Model ready", systemImage: "checkmark.circle")
        case .notPublished:
            Label(
                "The Escriba model isn't published yet. Choose a custom model folder to use one you exported.",
                systemImage: "exclamationmark.triangle"
            )
        case .failed(let message):
            Label("The model couldn't be loaded. \(message)", systemImage: "xmark.octagon")
        }
    }
}
