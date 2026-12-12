import Foundation

/// A keyboard event as an event tap or an NSEvent monitor sees it. `flags` are the raw CGEventFlags or
/// NSEvent.ModifierFlags bits, which agree, including the device-dependent ones that tell left from right.
public enum KeyEvent: Equatable, Sendable {
    case keyDown(keyCode: UInt16, flags: UInt64, isRepeat: Bool)
    case keyUp(keyCode: UInt16, flags: UInt64)
    case flagsChanged(keyCode: UInt16, flags: UInt64)
}

/// Turns the keyboard event stream into **Dictation** hotkey presses and releases, and says which events to swallow
/// so a combination's key isn't typed into the app being dictated into.
public struct ShortcutMatcher: Sendable {
    public struct Outcome: Equatable, Sendable {
        public var event: DictationEvent?
        public var swallow = false
    }

    private enum Press: Equatable {
        case up
        case down
        /// A modifier was let go before the key: the press is over, but the key's repeats and release still belong
        /// to it.
        case keyStillDown
    }

    /// Nil while recording a new shortcut in Settings, so pressing it there doesn't dictate.
    public var shortcut: DictationShortcut? {
        didSet { press = .up }
    }

    private var press = Press.up

    public init(shortcut: DictationShortcut?) {
        self.shortcut = shortcut
    }

    public mutating func handle(_ event: KeyEvent) -> Outcome {
        switch shortcut {
        case nil: Outcome()
        case .modifierKey(let key): handle(event, modifierKey: key)
        case .combination(let combination): handle(event, combination: combination)
        }
    }

    private func handle(_ event: KeyEvent, modifierKey key: ModifierKey) -> Outcome {
        switch event {
        case .keyDown:
            Outcome(event: .otherKeyDown)
        case .flagsChanged(let keyCode, let flags) where keyCode == key.keyCode:
            Outcome(event: key.isDown(in: flags) ? .hotkeyDown : .hotkeyUp)
        case .flagsChanged, .keyUp:
            Outcome()
        }
    }

    private mutating func handle(_ event: KeyEvent, combination: KeyCombination) -> Outcome {
        switch (press, event) {
        case (.down, .keyDown(combination.keyCode, _, _)), (.keyStillDown, .keyDown(combination.keyCode, _, true)):
            return Outcome(swallow: true)
        case (_, .keyDown(combination.keyCode, let flags, _)) where Modifiers(eventFlags: flags) == combination.modifiers:
            press = .down
            return Outcome(event: .hotkeyDown, swallow: true)
        case (.keyStillDown, .keyDown(combination.keyCode, _, false)):
            press = .up
            return Outcome(event: .otherKeyDown)
        case (.down, .keyUp(combination.keyCode, _)):
            press = .up
            return Outcome(event: .hotkeyUp, swallow: true)
        case (.keyStillDown, .keyUp(combination.keyCode, _)):
            press = .up
            return Outcome(swallow: true)
        case (.down, .flagsChanged(_, let flags)) where !Modifiers(eventFlags: flags).isSuperset(of: combination.modifiers):
            press = .keyStillDown
            return Outcome(event: .hotkeyUp)
        case (_, .keyDown):
            return Outcome(event: .otherKeyDown)
        default:
            return Outcome()
        }
    }
}
