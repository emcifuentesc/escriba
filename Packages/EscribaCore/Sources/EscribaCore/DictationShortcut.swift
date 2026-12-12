import Foundation

/// What starts **Dictation**: a modifier key pressed and released on its own, or a key combination.
public enum DictationShortcut: Hashable, Sendable, Codable {
    case modifierKey(ModifierKey)
    case combination(KeyCombination)

    public static let `default` = DictationShortcut.modifierKey(.rightCommand)

    public var modifierKey: ModifierKey? {
        if case .modifierKey(let key) = self { key } else { nil }
    }

    public var combination: KeyCombination? {
        if case .combination(let combination) = self { combination } else { nil }
    }

    /// "Right ⌥", "fn", "⌃⌥Space".
    @MainActor public var title: String {
        switch self {
        case .modifierKey(let key): key.title
        case .combination(let combination): combination.title
        }
    }
}

/// A modifier key on its own side of the keyboard, so Right Option and Left Option are different shortcuts.
public enum ModifierKey: String, CaseIterable, Sendable, Codable {
    case leftControl, rightControl
    case leftOption, rightOption
    case leftShift, rightShift
    case leftCommand, rightCommand
    case function

    /// Virtual key code macOS reports in the key's flagsChanged event.
    var keyCode: UInt16 {
        switch self {
        case .leftControl: 59
        case .rightControl: 62
        case .leftOption: 58
        case .rightOption: 61
        case .leftShift: 56
        case .rightShift: 60
        case .leftCommand: 55
        case .rightCommand: 54
        case .function: 63
        }
    }

    /// The device-dependent flag bit for this key alone, so the left and right keys are told apart.
    var flagMask: UInt64 {
        switch self {
        case .leftControl: 0x01
        case .rightControl: 0x2000
        case .leftOption: 0x20
        case .rightOption: 0x40
        case .leftShift: 0x02
        case .rightShift: 0x04
        case .leftCommand: 0x08
        case .rightCommand: 0x10
        case .function: 0x80_0000
        }
    }

    init?(keyCode: UInt16) {
        guard let key = Self.allCases.first(where: { $0.keyCode == keyCode }) else { return nil }
        self = key
    }

    /// Whether a flagsChanged event's flags say this key is down.
    func isDown(in flags: UInt64) -> Bool {
        flags & flagMask != 0
    }

    public var title: String {
        switch self {
        case .leftControl: "Left ⌃"
        case .rightControl: "Right ⌃"
        case .leftOption: "Left ⌥"
        case .rightOption: "Right ⌥"
        case .leftShift: "Left ⇧"
        case .rightShift: "Right ⇧"
        case .leftCommand: "Left ⌘"
        case .rightCommand: "Right ⌘"
        case .function: "fn"
        }
    }
}

/// The side-independent modifiers held with a key in a combination.
public struct Modifiers: OptionSet, Hashable, Sendable, Codable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let control = Modifiers(rawValue: 1 << 0)
    public static let option = Modifiers(rawValue: 1 << 1)
    public static let shift = Modifiers(rawValue: 1 << 2)
    public static let command = Modifiers(rawValue: 1 << 3)

    /// Reads the device-independent bits that CGEventFlags and NSEvent.ModifierFlags share. Function and Caps Lock
    /// are left out: macOS sets Function on arrow and F-keys by itself.
    public init(eventFlags: UInt64) {
        self = Self.eventFlagBits.reduce(into: []) { modifiers, entry in
            if eventFlags & entry.flag != 0 { modifiers.insert(entry.modifier) }
        }
    }

    private static let eventFlagBits: [(modifier: Modifiers, flag: UInt64)] = [
        (.control, 0x4_0000),
        (.option, 0x8_0000),
        (.shift, 0x2_0000),
        (.command, 0x10_0000),
    ]

    /// In the order the menus show them: ⌃⌥⇧⌘.
    public var symbols: String {
        [(Modifiers.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            .filter { contains($0.0) }
            .map(\.1)
            .joined()
    }
}

/// A non-modifier key held with at least one of ⌘, ⌃ or ⌥, so typing it alone or with Shift still types.
public struct KeyCombination: Hashable, Sendable, Codable {
    public let keyCode: UInt16
    public let modifiers: Modifiers

    public init(keyCode: UInt16, modifiers: Modifiers) throws(ShortcutRejection) {
        guard ModifierKey(keyCode: keyCode) == nil, keyCode != KeyName.capsLock else { throw .needsAKey }
        guard !modifiers.isDisjoint(with: [.command, .control, .option]) else { throw .needsCommandControlOrOption }
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            keyCode: container.decode(UInt16.self, forKey: .keyCode),
            modifiers: container.decode(Modifiers.self, forKey: .modifiers)
        )
    }

    /// "⌃⌥Space", "⌘⇧D".
    @MainActor public var title: String {
        modifiers.symbols + KeyName.of(keyCode)
    }
}

/// Why the recorder turned a shortcut down, phrased for the Settings field.
public enum ShortcutRejection: Error, Equatable, Sendable {
    case needsCommandControlOrOption
    case needsAKey
    case taken(by: String)

    public var message: String {
        switch self {
        case .needsCommandControlOrOption: "Hold ⌘, ⌃ or ⌥ with the key, or press a modifier key on its own."
        case .needsAKey: "Hold ⌘, ⌃ or ⌥ and press a key."
        case .taken(let other): "That's already the shortcut to \(other)."
        }
    }
}

public struct DictationSettings {
    static let shortcutKey = "dictation.shortcut"
    /// Before shortcuts could be recorded, the chosen modifier key's name was stored here.
    static let legacyHotkeyKey = "dictation.hotkey"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Unknown or damaged values fall back to the default.
    public var shortcut: DictationShortcut {
        get {
            if let data = defaults.data(forKey: Self.shortcutKey) {
                return (try? JSONDecoder().decode(DictationShortcut.self, from: data)) ?? .default
            }
            return defaults.string(forKey: Self.legacyHotkeyKey)
                .flatMap(ModifierKey.init(rawValue:))
                .map(DictationShortcut.modifierKey) ?? .default
        }
        nonmutating set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.shortcutKey)
            defaults.removeObject(forKey: Self.legacyHotkeyKey)
        }
    }

    /// On unless turned off: the sounds are the only feedback that doesn't need the user to look away from where
    /// they're typing.
    public var playsSounds: Bool {
        get { defaults.object(forKey: Self.playsSoundsKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.playsSoundsKey) }
    }

    static let playsSoundsKey = "dictation.playsSounds"

    /// Damaged values fall back to an empty vocabulary with Spoken Commands off.
    public var vocabulary: DictationVocabulary {
        get {
            defaults.data(forKey: Self.vocabularyKey)
                .flatMap { try? JSONDecoder().decode(DictationVocabulary.self, from: $0) } ?? DictationVocabulary()
        }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.vocabularyKey) }
    }

    static let vocabularyKey = "dictation.vocabulary"
}
