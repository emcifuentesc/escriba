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
            MenuBarMenu(permissions: appDelegate.permissions, updater: appDelegate.updates.updater)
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
                .modifier(SettingsOpenerAtLaunch())
        }

        Window("Live Session", id: LiveSessionWindow.windowID) {
            LiveSessionWindow()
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

        Window("Set Up Escriba", id: PermissionSetupView.windowID) {
            PermissionSetupView(permissions: appDelegate.permissions)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(appDelegate.permissions.needsSetupOnLaunch ? .presented : .suppressed)

        Settings {
            SettingsView()
                .environment(appDelegate.modelState)
                .environment(appDelegate.dictation)
                .environment(appDelegate.language)
                .environment(appDelegate.liveSession)
        }
    }
}

/// `-OpenSettings YES` at launch opens Settings, so a trial run can show it without clicking. Like
/// `LibraryWindowOpener`, it sits on the always-rendered menu bar label to have `openSettings` at hand.
private struct SettingsOpenerAtLaunch: ViewModifier {
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content.task {
            guard UserDefaults.standard.bool(forKey: "OpenSettings") else { return }
            openSettings()
            NSApp.activate()
        }
    }
}

private struct MenuBarMenu: View {
    let permissions: PermissionCenter
    let updater: SPUUpdater
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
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
                    open(PermissionSetupView.windowID)
                }
            }
        }
        Button("Permissions…") {
            open(PermissionSetupView.windowID)
        }
        Button("Settings…") {
            openSettings()
            NSApp.activate()
        }
        .keyboardShortcut(",")
        CheckForUpdatesButton(updater: updater)
        Divider()
        Button("Quit Escriba") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private func open(_ windowID: String) {
        openWindow(id: windowID)
        NSApp.activate()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let permissions = PermissionCenter(provider: SystemPermissionProvider())
    /// Checks the appcast on Sparkle's schedule (SUEnableAutomaticChecks in project.yml) and on "Check for Updates…".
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
        checkChip()
        modelState.provision()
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
        // `-SelectTranscript <id>[,<id>…]` at launch opens the Library on the first and moves to each next one every
        // 3 s, so a trial run can show Transcripts, and switch between them, without clicking.
        let ids = (UserDefaults.standard.string(forKey: "SelectTranscript") ?? "")
            .split(separator: ",").compactMap { UUID(uuidString: String($0)) }
        if !ids.isEmpty {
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
        guard let app = SourceAppCatalog.running().first(where: { $0.bundleID == wanted || String($0.id) == wanted }) else {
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
        alert.messageText = "This Mac isn't supported"
        alert.informativeText = "Escriba needs an Apple M3 chip or later. On this Mac it may be slow or fail to transcribe."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Try Anyway")

        if alert.runModal() == .alertSecondButtonReturn {
            chipCheck.tryAnyway()
        } else {
            NSApp.terminate(nil)
        }
    }
}
