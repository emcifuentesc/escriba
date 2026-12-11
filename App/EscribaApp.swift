import AppKit
import EscribaCore
import SwiftUI

@main
struct EscribaApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    var body: some Scene {
        MenuBarExtra("Escriba", systemImage: "waveform") {
            MenuBarMenu(permissions: appDelegate.permissions)
                .environment(appDelegate.modelState)
        }

        Window("Library", id: LibraryView.windowID) {
            LibraryView()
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
        }
    }
}

private struct MenuBarMenu: View {
    let permissions: PermissionCenter
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(ModelState.self) private var model

    var body: some View {
        ModelStatusView(phase: model.phase)
        Divider()
        Button("Open Library") {
            open(LibraryView.windowID)
        }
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
    let modelState = ModelState()
    private(set) lazy var dictation = DictationFeature(permissions: permissions, model: modelState)

    func applicationDidBecomeActive(_ notification: Notification) {
        permissions.refresh()
        dictation.refresh()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        checkChip()
        modelState.provision()
        dictation.refresh()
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
