import AppKit

/// `-SnapshotWindowsTo <folder>` at launch writes PNGs of Escriba's own windows, so a trial run can show the UI
/// without capturing anything else on screen. Each visible window is written every half second for 20 s, scrolled to
/// the top first. The menu bar item is written each time its image changes, so even a state that lasts a few
/// milliseconds shows up.
@MainActor
enum WindowSnapshots {
    private static var statusItemObservation: NSKeyValueObservation?

    static func startIfRequested() {
        guard let folder = UserDefaults.standard.string(forKey: "SnapshotWindowsTo").map({ URL(filePath: $0) }) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Task {
            for tick in 0..<40 {
                try? await Task.sleep(for: .milliseconds(500))
                if statusItemObservation == nil { observeStatusItem(writingTo: folder) }
                for window in NSApp.windows where window.isVisible && !isStatusItem(window) {
                    let name = window.title.isEmpty ? "window-\(window.windowNumber)" : window.title.replacingOccurrences(of: " ", with: "-")
                    write(window, to: folder.appending(path: "\(name)-\(String(format: "%02d", tick)).png"))
                }
            }
        }
    }

    private static func isStatusItem(_ window: NSWindow) -> Bool {
        window.className.contains("StatusBar")
    }

    private static func observeStatusItem(writingTo folder: URL) {
        guard let window = NSApp.windows.first(where: isStatusItem),
              let button = window.contentView.flatMap(button(in:)) else { return }
        var count = 0
        statusItemObservation = button.observe(\.image, options: [.initial, .new]) { button, _ in
            MainActor.assumeIsolated {
                guard let image = button.image, let tiff = image.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
                try? png.write(to: folder.appending(path: "menu-bar-item-\(String(format: "%02d", count)).png"))
                count += 1
            }
        }
    }

    private static func write(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView else { return }
        if let scrollView = descendant(of: view, as: NSScrollView.self), let documentView = scrollView.documentView {
            documentView.scroll(NSPoint(x: 0, y: documentView.isFlipped ? 0 : documentView.bounds.maxY))
            view.layoutSubtreeIfNeeded()
        }
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func button(in view: NSView) -> NSButton? {
        descendant(of: view, as: NSButton.self)
    }

    private static func descendant<View: NSView>(of view: NSView, as type: View.Type) -> View? {
        if let match = view as? View { return match }
        return view.subviews.lazy.compactMap { descendant(of: $0, as: type) }.first
    }
}
