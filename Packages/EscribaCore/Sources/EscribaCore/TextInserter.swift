import AppKit

/// Puts text at the cursor of whatever app has focus.
@MainActor
public protocol TextInserter {
    func insert(_ text: String)
}

/// Inserts by pasting: saves the pasteboard, writes the text, sends Cmd-V, then puts the saved contents back.
@MainActor
public final class PasteboardTextInserter: TextInserter {
    /// Tells clipboard managers (nspasteboard.org convention) not to record the dictated text.
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private let pasteboard: NSPasteboard
    private let restoreDelay: Duration
    private let paste: @MainActor () -> Void

    /// The target app reads the pasteboard when it handles Cmd-V, so restoring too soon pastes the old contents.
    public init(
        pasteboard: NSPasteboard = .general,
        restoreDelay: Duration = .milliseconds(300),
        paste: @escaping @MainActor () -> Void = PasteboardTextInserter.postCommandV
    ) {
        self.pasteboard = pasteboard
        self.restoreDelay = restoreDelay
        self.paste = paste
    }

    public func insert(_ text: String) {
        insertAndRestore(text)
    }

    /// Returns the restoration, so tests can wait for it.
    @discardableResult
    func insertAndRestore(_ text: String) -> Task<Void, Never> {
        let saved = PasteboardSnapshot(pasteboard)
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, Self.transientType], owner: nil)
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: Self.transientType)
        let ours = pasteboard.changeCount
        paste()

        return Task { [pasteboard, restoreDelay] in
            try? await Task.sleep(for: restoreDelay)
            // Someone copied something new in the meantime; theirs wins.
            guard pasteboard.changeCount == ours else { return }
            saved.restore(to: pasteboard)
        }
    }

    public static func postCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let vKey: CGKeyCode = 9
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: keyDown)
            event?.flags = .maskCommand
            event?.post(tap: .cgAnnotatedSessionEventTap)
        }
    }
}

/// Every item and every type on a pasteboard, copied out as data.
struct PasteboardSnapshot {
    private let items: [[(NSPasteboard.PasteboardType, Data)]]

    init(_ pasteboard: NSPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        pasteboard.writeObjects(items.map { entries in
            let item = NSPasteboardItem()
            for (type, data) in entries { item.setData(data, forType: type) }
            return item
        })
    }
}
