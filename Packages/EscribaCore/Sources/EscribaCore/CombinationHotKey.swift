import Carbon.HIToolbox
import os

/// Registers a **Dictation** shortcut that is a key combination as a system hot key. Unlike an event tap's key
/// presses, hot keys still arrive while another process holds Secure Event Input, which `loginwindow` can keep after
/// an unlock. macOS consumes the keystrokes, so they never reach the app being dictated into.
@MainActor
final class CombinationHotKey {
    nonisolated private static let id = EventHotKeyID(signature: OSType(0x4553_4443), id: 1)

    private let onEvent: @MainActor (DictationEvent) -> Void
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?

    init(onEvent: @escaping @MainActor (DictationEvent) -> Void) {
        self.onEvent = onEvent
    }

    /// Replaces the registered combination; nil unregisters it. Returns false when another app already owns it.
    @discardableResult
    func register(_ combination: KeyCombination?) -> Bool {
        installHandler()
        if let registration { UnregisterEventHotKey(registration) }
        registration = nil
        guard let combination else { return true }
        let status = RegisterEventHotKey(
            UInt32(combination.keyCode), combination.carbonModifiers, Self.id, GetApplicationEventTarget(), 0, &registration
        )
        guard status == noErr else {
            registration = nil
            Logger(subsystem: "com.emcifuentesc.Escriba", category: "dictation")
                .error("Couldn't register the Dictation shortcut as a hot key: \(status, privacy: .public)")
            return false
        }
        return true
    }

    private func installHandler() {
        guard handler == nil else { return }
        let kinds = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(
            GetApplicationEventTarget(), receiveCombinationHotKey, kinds.count, kinds,
            Unmanaged.passUnretained(self).toOpaque(), &handler
        )
    }

    nonisolated fileprivate static func owns(_ event: EventRef) -> Bool {
        hotKeyID(of: event) == id
    }

    fileprivate func receive(_ event: DictationEvent) {
        onEvent(event)
    }
}

/// Carbon delivers hot keys on the main thread.
private func receiveCombinationHotKey(_: EventHandlerCallRef?, event: EventRef?, userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, CombinationHotKey.owns(event) else { return OSStatus(eventNotHandledErr) }
    let dictationEvent: DictationEvent = GetEventKind(event) == UInt32(kEventHotKeyPressed) ? .hotkeyDown : .hotkeyUp
    let monitor = Int(bitPattern: userData)
    MainActor.assumeIsolated {
        Unmanaged<CombinationHotKey>.fromOpaque(UnsafeRawPointer(bitPattern: monitor)!).takeUnretainedValue().receive(dictationEvent)
    }
    return noErr
}

/// Which registered hot key an event is for. Every hot key handler on the application target sees every hot key, so
/// each one passes on the ones it didn't register.
func hotKeyID(of event: EventRef) -> EventHotKeyID? {
    var id = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
        MemoryLayout<EventHotKeyID>.size, nil, &id
    )
    return status == noErr ? id : nil
}

extension EventHotKeyID: @retroactive Equatable {
    public static func == (lhs: EventHotKeyID, rhs: EventHotKeyID) -> Bool {
        lhs.signature == rhs.signature && lhs.id == rhs.id
    }
}
