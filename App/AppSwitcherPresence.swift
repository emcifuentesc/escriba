import AppKit

/// Escriba lives in the menu bar (`LSUIElement`), and macOS leaves such apps out of Cmd-Tab, the Dock and Mission
/// Control's window icons. This makes it a regular app while it has a window open, and a menu bar app again after the
/// last one closes. Every window must be opened through `open`.
@MainActor
enum AppSwitcherPresence {
    private static var closeObservation: (any NSObjectProtocol)?

    /// Runs `openWindow` and brings Escriba forward. The policy changes first: an app activated as a menu bar app
    /// doesn't get the menu bar when it turns regular afterwards.
    static func open(_ openWindow: () -> Void) {
        observeClosing()
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        openWindow()
        NSApp.activate()
    }

    private static func observeClosing() {
        guard closeObservation == nil else { return }
        closeObservation = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: nil
        ) { notification in
            // AppKit posts window notifications on the main thread.
            nonisolated(unsafe) let object = notification.object
            MainActor.assumeIsolated {
                if let window = object as? NSWindow { windowWillClose(window) }
            }
        }
    }

    private static func windowWillClose(_ closing: NSWindow) {
        guard counts(closing) else { return }
        // Hiding Escriba makes its windows invisible, but they are still open.
        let othersOpen = NSApp.windows.contains {
            $0 !== closing && counts($0) && ($0.isVisible || $0.isMiniaturized || NSApp.isHidden)
        }
        if !othersOpen { NSApp.setActivationPolicy(.accessory) }
    }

    /// Panels, such as the floating pills and alerts, don't count.
    private static func counts(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled) && !(window is NSPanel)
    }
}
