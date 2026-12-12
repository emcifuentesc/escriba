import Foundation

/// A keyboard event as an event tap or an NSEvent monitor sees it. `flags` are the raw CGEventFlags or
/// NSEvent.ModifierFlags bits, which agree, including the device-dependent ones that tell left from right.
public enum KeyEvent: Equatable, Sendable {
    case keyDown(keyCode: UInt16, flags: UInt64, isRepeat: Bool)
    case keyUp(keyCode: UInt16, flags: UInt64)
    case flagsChanged(keyCode: UInt16, flags: UInt64)
}

/// Turns the keyboard event stream into presses and releases of a **Dictation** shortcut that is a modifier key on
/// its own. A combination is a system hot key instead (`CombinationHotKey`), which still arrives while another
/// process holds Secure Event Input and hides ordinary key presses from event taps.
public struct ShortcutMatcher: Sendable {
    /// Nil while the shortcut is a combination, or while a new shortcut is recorded in Settings.
    public var modifierKey: ModifierKey?

    public init(modifierKey: ModifierKey?) {
        self.modifierKey = modifierKey
    }

    public func handle(_ event: KeyEvent) -> DictationEvent? {
        guard let modifierKey else { return nil }
        return switch event {
        case .keyDown:
            .otherKeyDown
        case .flagsChanged(let keyCode, let flags) where keyCode == modifierKey.keyCode:
            modifierKey.isDown(in: flags) ? .hotkeyDown : .hotkeyUp
        case .flagsChanged, .keyUp:
            nil
        }
    }
}
