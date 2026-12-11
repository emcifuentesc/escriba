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

/// Escriba lives in the menu bar and is rarely active, so a scheduled update's alert would open behind other apps.
/// Bringing Escriba forward when one is found makes it seen.
final class UpdateAlertPresenter: NSObject, SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        // Sparkle's user driver calls its delegate on the main thread.
        if handleShowingUpdate, !state.userInitiated {
            MainActor.assumeIsolated { NSApp.activate() }
        }
    }
}
