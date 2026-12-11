import AppKit
import SwiftUI

/// A small glass capsule near the bottom of the screen the pointer is on. It never takes focus, so typing still goes
/// to the app the user is in. Clicks pass through it unless it is `clickable`.
@MainActor
final class FloatingPill {
    private let heightAboveDock: CGFloat
    private let clickable: Bool
    private lazy var panel: NSPanel = {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = !clickable
        panel.hidesOnDeactivate = false
        return panel
    }()

    init(heightAboveDock: CGFloat, clickable: Bool = false) {
        self.heightAboveDock = heightAboveDock
        self.clickable = clickable
    }

    func show(_ label: some View) {
        let host = FirstClickHostingView(rootView: PillBackground(label: label))
        host.setFrameSize(host.fittingSize)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.minY + heightAboveDock))
        }
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }
}

/// The panel never becomes key, so without this the first click would only be spent activating it.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct PillBackground<Label: View>: View {
    let label: Label

    var body: some View {
        label
            .font(.callout.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .padding(4)
    }
}
