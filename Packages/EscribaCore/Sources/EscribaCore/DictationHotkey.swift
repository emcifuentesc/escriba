import Foundation

/// The single modifier key held down to dictate.
public enum DictationHotkey: String, CaseIterable, Sendable {
    case rightOption
    case leftOption
    case rightCommand
    case rightControl
    case rightShift
    case function

    public static let `default`: DictationHotkey = .rightOption

    /// Virtual key code macOS reports in the key's flagsChanged event.
    var keyCode: Int64 {
        switch self {
        case .rightOption: 61
        case .leftOption: 58
        case .rightCommand: 54
        case .rightControl: 62
        case .rightShift: 60
        case .function: 63
        }
    }

    /// The device-dependent flag bit for this key alone, so the left and right keys are told apart.
    var flagMask: UInt64 {
        switch self {
        case .rightOption: 0x40
        case .leftOption: 0x20
        case .rightCommand: 0x10
        case .rightControl: 0x2000
        case .rightShift: 0x04
        case .function: 0x80_0000
        }
    }

    /// Maps a flagsChanged event to a hotkey press or release; nil when another modifier changed.
    public func event(keyCode: Int64, flags: UInt64) -> DictationEvent? {
        guard keyCode == self.keyCode else { return nil }
        return flags & flagMask != 0 ? .hotkeyDown : .hotkeyUp
    }
}

public struct DictationSettings {
    static let hotkeyKey = "dictation.hotkey"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var hotkey: DictationHotkey {
        get { defaults.string(forKey: Self.hotkeyKey).flatMap(DictationHotkey.init(rawValue:)) ?? .default }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.hotkeyKey) }
    }
}
