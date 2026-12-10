import AppKit
import EscribaCore
import SwiftUI

@main
struct EscribaApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    var body: some Scene {
        MenuBarExtra("Escriba", systemImage: "waveform") {
            MenuBarMenu()
        }

        Window("Library", id: LibraryView.windowID) {
            LibraryView()
        }
        .defaultLaunchBehavior(.suppressed)
    }
}

private struct MenuBarMenu: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open Library") {
            openWindow(id: LibraryView.windowID)
            NSApp.activate()
        }
        Divider()
        Button("Quit Escriba") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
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
