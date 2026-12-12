import CoreGraphics
import Foundation
import os
import Synchronization

/// Watches for the **Dictation** shortcut. A modifier key on its own is read from an event tap, which needs
/// Accessibility; it only listens, so no keystroke on the Mac ever waits for Escriba. A combination is a system hot
/// key (`CombinationHotKey`). The tap runs on its own thread so it never waits behind Escriba's main thread.
@MainActor
public final class HotkeyMonitor {
    /// Nil stops matching, while a new shortcut is recorded in Settings.
    public var shortcut: DictationShortcut? {
        didSet { apply() }
    }

    private let tap: Tap
    private let hotKey: CombinationHotKey

    public init(shortcut: DictationShortcut?, onEvent: @escaping @MainActor @Sendable (DictationEvent) -> Void) {
        self.shortcut = shortcut
        tap = Tap(matcher: ShortcutMatcher(modifierKey: shortcut?.modifierKey), onEvent: onEvent)
        hotKey = CombinationHotKey(onEvent: onEvent)
    }

    public var isRunning: Bool { tap.port.withLock { $0 != nil } }

    /// Installs the tap and registers a combination if it isn't already; returns false while Accessibility isn't
    /// granted.
    @discardableResult
    public func start() -> Bool {
        if isRunning { return true }
        let events: [CGEventType] = [.keyDown, .flagsChanged]
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: events.reduce(0) { $0 | CGEventMask(1 << $1.rawValue) },
            callback: receiveTapEvent,
            userInfo: Unmanaged.passUnretained(tap).toOpaque()
        ) else { return false }
        hotkeyLog.info("Installed the Dictation shortcut's tap")
        let sendable = SendablePort(port: port)
        tap.port.withLock { $0 = sendable }
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, sendable.port, 0), .commonModes)
            CFRunLoopRun()
        }
        thread.name = "Escriba dictation shortcut"
        thread.qualityOfService = .userInteractive
        thread.start()
        apply()
        return true
    }

    private func apply() {
        let modifierKey = shortcut?.modifierKey
        tap.matcher.withLock { $0.modifierKey = modifierKey }
        if isRunning { hotKey.register(shortcut?.combination) }
    }
}

private let hotkeyLog = Logger(subsystem: "com.emcifuentesc.Escriba", category: "dictation")

/// The tap calls this on its own thread. A closure written inside the `@MainActor` monitor would inherit its isolation,
/// and Swift traps when it runs off the main thread.
nonisolated func receiveTapEvent(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    Unmanaged<Tap>.fromOpaque(userInfo!).takeUnretainedValue().receive(type: type, event: event)
}

/// CFMachPort is thread-safe; it only crosses to the tap thread to re-enable the tap.
struct SendablePort: @unchecked Sendable {
    let port: CFMachPort
}

/// Owned by the monitor for the life of the app, which the tap's unretained pointer relies on.
final class Tap: Sendable {
    let matcher: Mutex<ShortcutMatcher>
    let port = Mutex<SendablePort?>(nil)
    private let onEvent: @MainActor @Sendable (DictationEvent) -> Void

    init(matcher: ShortcutMatcher, onEvent: @escaping @MainActor @Sendable (DictationEvent) -> Void) {
        self.matcher = Mutex(matcher)
        self.onEvent = onEvent
    }

    func receive(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags.rawValue
        let keyEvent: KeyEvent
        switch type {
        case .keyDown:
            keyEvent = .keyDown(keyCode: keyCode, flags: flags, isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
        case .flagsChanged:
            keyEvent = .flagsChanged(keyCode: keyCode, flags: flags)
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            hotkeyLog.error("The Dictation shortcut's tap was disabled (\(type.rawValue, privacy: .public)); re-enabling it")
            if let port = port.withLock({ $0 }) { CGEvent.tapEnable(tap: port.port, enable: true) }
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
        if let dictationEvent = matcher.withLock({ $0.handle(keyEvent) }) {
            DispatchQueue.main.async { [onEvent] in
                MainActor.assumeIsolated { onEvent(dictationEvent) }
            }
        }
        return Unmanaged.passUnretained(event)
    }
}
