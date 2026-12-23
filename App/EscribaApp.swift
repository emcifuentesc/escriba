import AppKit
import EscribaCore
import os
import Sparkle
import SwiftUI

@main
struct EscribaApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarMenu(permissions: appDelegate.permissions)
                .environment(appDelegate.settingsNavigation)
                .environment(appDelegate.modelState)
                .environment(appDelegate.library)
                .environment(appDelegate.dictation)
                .environment(appDelegate.language)
                .environment(appDelegate.liveSession)
        } label: {
            LiveSessionMenuBarLabel()
                .environment(appDelegate.language)
                .environment(appDelegate.dictation)
                .environment(appDelegate.liveSession)
                .modifier(LibraryWindowOpener(library: appDelegate.library))
                .modifier(SettingsOpenerAtLaunch(permissions: appDelegate.permissions))
                .environment(appDelegate.settingsNavigation)
        }

        Window("Live Session", id: LiveSessionWindow.windowID) {
            LiveSessionWindow()
                .environment(appDelegate.settingsNavigation)
                .environment(appDelegate.liveSession)
                .environment(appDelegate.language)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        Window("Library", id: LibraryView.windowID) {
            LibraryView()
                .environment(appDelegate.library)
                .environment(appDelegate.liveSession)
        }
        .defaultLaunchBehavior(.suppressed)

        Settings {
            SettingsView(permissions: appDelegate.permissions, updater: appDelegate.updates.updater)
                .environment(appDelegate.settingsNavigation)
                .environment(appDelegate.modelState)
                .environment(appDelegate.library)
                .environment(appDelegate.dictation)
                .environment(appDelegate.language)
                .environment(appDelegate.liveSession)
        }
    }
}

/// Opens Settings on Permissions at first launch, until the user has seen it. `-OpenSettings YES` at launch opens
/// Settings too, on the tab `-SettingsTab <name>` names, so a trial run can show it without clicking. Like
/// `LibraryWindowOpener`, it sits on the always-rendered menu bar label to have `openSettings` at hand.
private struct SettingsOpenerAtLaunch: ViewModifier {
    let permissions: PermissionCenter
    @Environment(\.openSettings) private var openSettings
    @Environment(SettingsNavigation.self) private var navigation

    func body(content: Content) -> some View {
        content.task {
            if permissions.needsSetupOnLaunch {
                navigation.show(.permissions, with: openSettings)
            } else if UserDefaults.standard.bool(forKey: "OpenSettings") {
                navigation.show(navigation.tab, with: openSettings)
            }
        }
    }
}

private struct MenuBarMenu: View {
    let permissions: PermissionCenter
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(SettingsNavigation.self) private var navigation
    @Environment(ModelState.self) private var model
    @Environment(LibraryModel.self) private var library

    var body: some View {
        ModelStatusView(phase: model.phase)
        Divider()
        ActiveLanguagePicker()
        RecentDictationsMenu()
        Divider()
        Button("Open Library") {
            open(LibraryView.windowID)
        }
        Button("Transcribe File…") {
            open(LibraryView.windowID)
            library.chooseFile()
        }
        LiveSessionMenu()
        ForEach(Feature.allCases, id: \.self) { feature in
            let missing = permissions.missingPermissions(for: feature)
            if !missing.isEmpty {
                Button("\(feature.title) needs \(missing.map(\.title).formatted(.list(type: .and)))") {
                    navigation.show(.permissions, with: openSettings)
                }
            }
        }
        Button("Settings…") {
            navigation.show(navigation.tab, with: openSettings)
        }
        .keyboardShortcut(",")
        Divider()
        Button("Quit Escriba") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private func open(_ windowID: String) {
        AppSwitcherPresence.open { openWindow(id: windowID) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let permissions = PermissionCenter(provider: SystemPermissionProvider())
    let settingsNavigation = SettingsNavigation()
    /// Checks the appcast on Sparkle's schedule (SUEnableAutomaticChecks in project.yml) and from Settings' Updates tab.
    let updates: SPUStandardUpdaterController
    /// Sparkle holds its delegate weakly.
    private let updateAlerts: UpdateAlertPresenter
    let modelState = ModelState()
    /// One for the whole app, so the speaker models load once for File Transcriptions and Live Sessions.
    let diarizer = FluidAudioDiarizer()
    let language = LanguageFeature()
    /// Dictation and Live Sessions claim it; the Queue yields while they do.
    let activity = InteractiveActivity()
    private(set) lazy var dictation = DictationFeature(permissions: permissions, model: modelState, language: language, activity: activity)
    lazy var library = LibraryModel(model: modelState, diarizer: diarizer, activity: activity)
    private(set) lazy var liveSession = LiveSessionFeature(
        permissions: permissions,
        model: modelState,
        library: library,
        diarizer: diarizer,
        activity: activity
    )

    override init() {
        let alerts = UpdateAlertPresenter()
        updateAlerts = alerts
        updates = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: alerts)
        super.init()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        library.transcribe(urls)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        permissions.refresh()
        dictation.refresh()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ShortcutsDependencies.register(self)
        checkChip()
        modelState.provision()
        // `-UseModel <nano|large>` at launch switches to it, so a trial run can drive it without clicking.
        if let model = UserDefaults.standard.string(forKey: "UseModel").flatMap(SpeechModel.init(rawValue:)) {
            modelState.use(model)
        }
        language.start()
        dictation.refresh()
        WindowSnapshots.startIfRequested()
        dictation.simulateIfRequested()
        // `-RecoverInterruptedLiveSession YES` at launch recovers the newest, so a trial run can drive it without clicking.
        if let newest = liveSession.offerRecovery(), UserDefaults.standard.bool(forKey: "RecoverInterruptedLiveSession") {
            liveSession.recover(newest)
        }
        // `-SendToObsidian <Transcript id>` at launch sends it, so a trial run can drive the flow without clicking.
        if let id = UserDefaults.standard.string(forKey: "SendToObsidian").flatMap(UUID.init(uuidString:)),
           let transcript = library.transcripts.first(where: { $0.id == id }) {
            library.sendToObsidian(transcript)
        }
        // `-SummarizeTranscript <Transcript id>` at launch summarizes it, so a trial run can drive it without clicking.
        if let id = UserDefaults.standard.string(forKey: "SummarizeTranscript").flatMap(UUID.init(uuidString:)),
           let transcript = library.transcripts.first(where: { $0.id == id }) {
            library.summarize(transcript)
        }
        // `-SelectTranscript <id>[,<id>…]` at launch opens the Library on the first and moves to each next one every
        // 3 s, so a trial run can show Transcripts, and switch between them, without clicking. With
        // `-SelectTogether YES` it selects them all at once instead, as Shift-click does.
        let ids = (UserDefaults.standard.string(forKey: "SelectTranscript") ?? "")
            .split(separator: ",").compactMap { UUID(uuidString: String($0)) }
        if UserDefaults.standard.bool(forKey: "SelectTogether"), let first = ids.first {
            library.show(first)
            library.selectedIDs = Set(ids)
        } else if !ids.isEmpty {
            Task { [library] in
                for (index, id) in ids.enumerated() {
                    if index > 0 { try? await Task.sleep(for: .seconds(3)) }
                    library.show(id)
                }
            }
        }
        // `-StartLiveSession <pid or bundle ID>` at launch starts one on that Source App, and
        // `-StopLiveSessionAfter <seconds>` stops it, so a trial run can drive it without clicking.
        if let wanted = UserDefaults.standard.string(forKey: "StartLiveSession") {
            startLiveSession(on: wanted)
        }
        let stopAfter = UserDefaults.standard.integer(forKey: "StopLiveSessionAfter")
        if stopAfter > 0 {
            Task { [liveSession] in
                try? await Task.sleep(for: .seconds(stopAfter))
                liveSession.stop()
            }
        }
    }

    private static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "live-session")

    private func startLiveSession(on wanted: String) {
        guard let app = SourceAppCatalog.app(wanted, in: SourceAppCatalog.running()) else {
            library.failure = "No Source App matches \(wanted)."
            Self.log.error("No Source App matches \(wanted, privacy: .public)")
            return
        }
        do {
            try liveSession.start(app, language: language.active.language)
        } catch {
            library.failure = error.localizedDescription
            Self.log.error("The Live Session didn't start: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func checkChip() {
        let chipCheck = ChipCheck()
        guard chipCheck.support == .unsupported else { return }

        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Escriba hasn't been tested on this Mac"
        alert.informativeText = "Escriba is tested on Macs with an Apple M3 chip or later. It hasn't been validated on this one yet, so it may be slower or not fully work."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Quit")

        if alert.runModal() == .alertFirstButtonReturn {
            chipCheck.tryAnyway()
        } else {
            NSApp.terminate(nil)
        }
    }
}
