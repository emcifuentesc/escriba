import EscribaCore
import SwiftUI

/// Shown while Dictation listens: pulsing while the key is held, with a lock once a double-tap keeps it listening.
@MainActor
final class ListeningIndicator: DictationIndicator {
    private let pill = FloatingPill(heightAboveDock: 48)

    func show(_ style: DictationIndicatorStyle) {
        switch style {
        case .holding:
            pill.show(Label("Listening", systemImage: "mic.fill").symbolEffect(.pulse))
        case .locked:
            pill.show(Label("Listening, tap to finish", systemImage: "lock.fill"))
        }
    }

    func hide() {
        pill.hide()
    }
}
