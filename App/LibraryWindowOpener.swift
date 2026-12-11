import AppKit
import SwiftUI

/// Opens the Library window whenever `LibraryModel` asks, such as for a file opened from Finder while the window is
/// closed. It must sit in a view that is always rendered, like the menu bar label, to have `openWindow` at hand.
struct LibraryWindowOpener: ViewModifier {
    let library: LibraryModel
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onChange(of: library.windowRequests) {
            openWindow(id: LibraryView.windowID)
            NSApp.activate()
        }
    }
}
