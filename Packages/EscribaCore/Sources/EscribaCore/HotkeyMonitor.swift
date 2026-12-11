import CoreGraphics
import Foundation

/// Watches every app's key events through a listen-only event tap, which needs Accessibility.
@MainActor
public final class HotkeyMonitor {
    public var hotkey: DictationHotkey
    private let onEvent: @MainActor (DictationEvent) -> Void
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    public init(hotkey: DictationHotkey, onEvent: @escaping @MainActor (DictationEvent) -> Void) {
        self.hotkey = hotkey
        self.onEvent = onEvent
    }

    public var isRunning: Bool { tap != nil }

    /// Installs the tap if it isn't already; returns false while Accessibility isn't granted.
    @discardableResult
    public func start() -> Bool {
        if tap != nil { return true }
        let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue) | CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userInfo!).takeUnretainedValue()
                MainActor.assumeIsolated { monitor.receive(type: type, event: event) }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.tap = tap
        self.source = source
        return true
    }

    public func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        self.tap = nil
        source = nil
    }

    private func receive(type: CGEventType, event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .keyDown:
            onEvent(.otherKeyDown)
        case .flagsChanged:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            if let dictationEvent = hotkey.event(keyCode: keyCode, flags: event.flags.rawValue) {
                onEvent(dictationEvent)
            }
        default:
            break
        }
    }
}
