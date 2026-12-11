import Carbon.HIToolbox
import Foundation

/// The key combination that cycles the **Active Language** through the **Language Set**.
public enum LanguageHotkey: String, CaseIterable, Sendable {
    case controlOptionL
    case controlOptionK
    case controlShiftL
    case controlOptionCommandL

    public static let `default`: LanguageHotkey = .controlOptionL

    var keyCode: UInt32 {
        switch self {
        case .controlOptionL, .controlShiftL, .controlOptionCommandL: UInt32(kVK_ANSI_L)
        case .controlOptionK: UInt32(kVK_ANSI_K)
        }
    }

    var carbonModifiers: UInt32 {
        switch self {
        case .controlOptionL, .controlOptionK: UInt32(controlKey | optionKey)
        case .controlShiftL: UInt32(controlKey | shiftKey)
        case .controlOptionCommandL: UInt32(controlKey | optionKey | cmdKey)
        }
    }
}

/// Registers a system-wide hot key. Unlike the Dictation key's event tap, it consumes the keystroke and needs no
/// Accessibility access.
@MainActor
public final class LanguageHotkeyMonitor {
    public var hotkey: LanguageHotkey {
        didSet { register() }
    }

    private let onPress: @MainActor () -> Void
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?

    public init(hotkey: LanguageHotkey, onPress: @escaping @MainActor () -> Void) {
        self.hotkey = hotkey
        self.onPress = onPress
    }

    public var isRunning: Bool { registration != nil }

    /// Safe to call repeatedly. Returns false when another app already owns the combination.
    @discardableResult
    public func start() -> Bool {
        if handler == nil {
            var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(
                GetApplicationEventTarget(),
                { _, _, userData in
                    let monitor = Unmanaged<LanguageHotkeyMonitor>.fromOpaque(userData!).takeUnretainedValue()
                    MainActor.assumeIsolated { monitor.onPress() }
                    return noErr
                },
                1,
                &pressed,
                Unmanaged.passUnretained(self).toOpaque(),
                &handler
            )
        }
        return register()
    }

    @discardableResult
    private func register() -> Bool {
        if let registration { UnregisterEventHotKey(registration) }
        registration = nil
        guard handler != nil else { return false }
        let id = EventHotKeyID(signature: OSType(0x4553_4C47), id: 1)
        let status = RegisterEventHotKey(
            hotkey.keyCode,
            hotkey.carbonModifiers,
            id,
            GetApplicationEventTarget(),
            0,
            &registration
        )
        guard status == noErr else {
            registration = nil
            return false
        }
        return true
    }
}
