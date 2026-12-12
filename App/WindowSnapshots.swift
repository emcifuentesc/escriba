import AppKit

/// `-SnapshotWindowsTo <folder>` at launch writes a PNG of each of Escriba's visible windows, the menu bar item
/// included, every half second for 20 s. A trial run can then show the UI without capturing anything but Escriba.
/// Scrolling windows, like Settings, are scrolled to the top first.
@MainActor
enum WindowSnapshots {
    static func startIfRequested() {
        guard let folder = UserDefaults.standard.string(forKey: "SnapshotWindowsTo").map({ URL(filePath: $0) }) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Task {
            for tick in 0..<40 {
                try? await Task.sleep(for: .milliseconds(500))
                for window in NSApp.windows where window.isVisible {
                    write(window, to: folder.appending(path: "\(name(of: window))-\(String(format: "%02d", tick)).png"))
                }
            }
        }
    }

    private static func name(of window: NSWindow) -> String {
        let name = window.className.contains("StatusBar") ? "menu-bar-item" : window.title
        return name.isEmpty ? "window-\(window.windowNumber)" : name.replacingOccurrences(of: " ", with: "-")
    }

    private static func write(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView else { return }
        if let scrollView = scrollView(in: view), let documentView = scrollView.documentView {
            documentView.scroll(NSPoint(x: 0, y: documentView.isFlipped ? 0 : documentView.bounds.maxY))
            view.layoutSubtreeIfNeeded()
        }
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        return view.subviews.lazy.compactMap(scrollView(in:)).first
    }
}
