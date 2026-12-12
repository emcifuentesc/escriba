import Foundation

/// Reads the shortcut the user presses into a Settings field: a modifier key pressed and let go on its own, or a
/// combination. Escape on its own cancels.
public struct ShortcutRecorder: Sendable {
    public enum Outcome: Equatable, Sendable {
        case recorded(DictationShortcut)
        case rejected(ShortcutRejection)
        case cancelled
    }

    /// Whether a modifier key on its own counts; only the Dictation shortcut can be one.
    private let allowsModifierKey: Bool
    /// Combinations other shortcuts already use, with what they do: "switch the language".
    private let taken: [KeyCombination: String]
    private var held: Set<ModifierKey> = []
    /// The modifier pressed first, while it is still the only one and no key has been pressed with it.
    private var lone: ModifierKey?

    public init(allowsModifierKey: Bool, taken: [KeyCombination: String] = [:]) {
        self.allowsModifierKey = allowsModifierKey
        self.taken = taken
    }

    public mutating func handle(_ event: KeyEvent) -> Outcome? {
        switch event {
        case .flagsChanged(let keyCode, let flags):
            guard let key = ModifierKey(keyCode: keyCode) else { return nil }
            if key.isDown(in: flags) {
                lone = held.isEmpty ? key : nil
                held.insert(key)
                return nil
            }
            held.remove(key)
            guard key == lone, held.isEmpty else { return nil }
            lone = nil
            return allowsModifierKey ? .recorded(.modifierKey(key)) : .rejected(.needsAKey)
        case .keyDown(let keyCode, let flags, isRepeat: false):
            lone = nil
            let modifiers = Modifiers(eventFlags: flags)
            if keyCode == KeyName.escape, modifiers.isEmpty { return .cancelled }
            do throws(ShortcutRejection) {
                let combination = try KeyCombination(keyCode: keyCode, modifiers: modifiers)
                if let other = taken[combination] { return .rejected(.taken(by: other)) }
                return .recorded(.combination(combination))
            } catch {
                return .rejected(error)
            }
        case .keyDown, .keyUp:
            return nil
        }
    }
}
