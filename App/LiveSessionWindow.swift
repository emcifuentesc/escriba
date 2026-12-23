import AppKit
import EscribaCore
import SwiftUI
import UniformTypeIdentifiers

/// Starts a Live Session: the Source App to capture and the language, fixed for the whole session.
struct LiveSessionWindow: View {
    static let windowID = "live-session"

    @Environment(LiveSessionFeature.self) private var liveSession
    @Environment(LanguageFeature.self) private var activeLanguage
    @Environment(SettingsNavigation.self) private var navigation
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    @State private var apps: [SourceApp] = []
    @State private var selection: SourceApp.ID?
    @State private var language: Language = .auto
    @State private var speakerCount: Int?
    @State private var failure: String?
    @State private var outputRoute = AudioOutputRoute.other

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Start a Live Session").font(.title2.bold())
                Text("Escriba records the app your meeting is in and your microphone, shows a Draft Transcript as people speak, and settles the Speakers when you stop.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Source App").font(.headline)
                List(apps, selection: $selection) { app in
                    SourceAppRow(app: app)
                }
                .frame(height: 220)
                Text("Only this app's sound is recorded. Browsers are captured as a whole: sound from every tab is recorded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Picker("Language", selection: $language) {
                    ForEach(Language.allCases, id: \.self) { language in
                        Text(language.name).tag(language)
                    }
                }
                Text("The language stays fixed for the whole session, even if you switch the Dictation language.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Picker("Other people speaking", selection: $speakerCount) { SpeakerCountOptions(besidesMe: false) }
                Text("Optional. If you know how many people will speak, not counting you, Escriba is less likely to take two of them for one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if outputRoute == .builtInSpeakers {
                Label("Sound is playing through the Mac's speakers. Use headphones to keep other voices out of your microphone.", systemImage: "headphones")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !liveSession.missingPermissions.isEmpty {
                HStack {
                    Label(
                        "A Live Session needs \(liveSession.missingPermissions.map(\.title).formatted(.list(type: .and))).",
                        systemImage: "exclamationmark.triangle"
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Set Up Permissions…") {
                        navigation.show(.permissions, with: openSettings)
                    }
                }
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.octagon").foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Start") { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedApp == nil || !liveSession.missingPermissions.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480)
        .onAppear {
            language = activeLanguage.active.language
            speakerCount = nil
            failure = nil
            liveSession.permissions.refresh()
            NSApp.activate()
        }
        .task {
            while !Task.isCancelled {
                apps = SourceAppCatalog.running()
                outputRoute = AudioOutputRoute.current()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var selectedApp: SourceApp? { apps.first { $0.id == selection } }

    private func start() {
        guard let app = selectedApp else { return }
        do {
            try liveSession.start(app, language: language, speakerCount: speakerCount)
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct SourceAppRow: View {
    let app: SourceApp

    var body: some View {
        HStack {
            Image(nsImage: NSRunningApplication(processIdentifier: app.id)?.icon ?? NSWorkspace.shared.icon(for: .unixExecutable))
                .resizable()
                .frame(width: 20, height: 20)
            Text(app.name)
            Spacer()
            if app.isPlaying {
                Label("Playing", systemImage: "speaker.wave.2.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
