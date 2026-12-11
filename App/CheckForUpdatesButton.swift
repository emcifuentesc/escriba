import Sparkle
import SwiftUI

/// The menu's "Check for Updates…", disabled while Sparkle is already checking or installing.
struct CheckForUpdatesButton: View {
    let updater: SPUUpdater
    @State private var canCheck = false

    var body: some View {
        Button("Check for Updates…") {
            updater.checkForUpdates()
            NSApp.activate()
        }
        .disabled(!canCheck)
        .onReceive(updater.publisher(for: \.canCheckForUpdates)) { canCheck = $0 }
    }
}
