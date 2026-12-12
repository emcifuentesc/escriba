import Carbon.HIToolbox
import Foundation

extension KeyCombination {
    /// Control-Option-L cycles the **Active Language** through the **Language Set** until the user records another.
    public static let languageCycleDefault = try! KeyCombination(keyCode: UInt16(kVK_ANSI_L), modifiers: [.control, .option])

    var carbonModifiers: UInt32 {
        var carbon = 0
        if modifiers.contains(.control) { carbon |= controlKey }
        if modifiers.contains(.option) { carbon |= optionKey }
        if modifiers.contains(.shift) { carbon |= shiftKey }
        if modifiers.contains(.command) { carbon |= cmdKey }
        return UInt32(carbon)
    }
}

/// Registers a system-wide hot key. Unlike the Dictation shortcut's event tap, it consumes the keystroke and needs
/// no Accessibility access.
@MainActor
public final class LanguageHotkeyMonitor {
    /// Nil unregisters it, while a new shortcut is recorded in Settings.
    public var shortcut: KeyCombination? {
        didSet { register() }
    }

    nonisolated static let id = EventHotKeyID(signature: OSType(0x4553_4C47), id: 1)

    private let onPress: @MainActor () -> Void
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?

    public init(shortcut: KeyCombination?, onPress: @escaping @MainActor () -> Void) {
        self.shortcut = shortcut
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
                { _, event, userData in
                    guard let event, hotKeyID(of: event) == LanguageHotkeyMonitor.id else { return OSStatus(eventNotHandledErr) }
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
        guard handler != nil, let shortcut else { return false }
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode),
            shortcut.carbonModifiers,
            Self.id,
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
