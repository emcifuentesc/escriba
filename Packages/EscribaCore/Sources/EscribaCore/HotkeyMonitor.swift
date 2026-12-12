import CoreGraphics
import Foundation
import os
import Synchronization

/// Watches every app's key events for the **Dictation** shortcut through an event tap, which needs Accessibility.
/// The tap filters rather than only listens, so a combination's keystrokes never reach the app being dictated into.
/// It runs on its own thread: every keystroke on the Mac waits for a filtering tap, so it must never wait behind
/// Escriba's main thread.
@MainActor
public final class HotkeyMonitor {
    /// Nil stops matching, while a new shortcut is recorded in Settings.
    public var shortcut: DictationShortcut? {
        didSet {
            let shortcut = shortcut
            tap.matcher.withLock { $0.shortcut = shortcut }
        }
    }

    private let tap: Tap

    public init(shortcut: DictationShortcut?, onEvent: @escaping @MainActor @Sendable (DictationEvent) -> Void) {
        self.shortcut = shortcut
        tap = Tap(matcher: ShortcutMatcher(shortcut: shortcut), onEvent: onEvent)
    }

    public var isRunning: Bool { tap.port.withLock { $0 != nil } }

    /// Installs the tap if it isn't already; returns false while Accessibility isn't granted.
    @discardableResult
    public func start() -> Bool {
        if isRunning { return true }
        let events: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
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
        return true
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
        case .keyUp:
            keyEvent = .keyUp(keyCode: keyCode, flags: flags)
        case .flagsChanged:
            keyEvent = .flagsChanged(keyCode: keyCode, flags: flags)
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            hotkeyLog.error("The Dictation shortcut's tap was disabled (\(type.rawValue, privacy: .public)); re-enabling it")
            if let port = port.withLock({ $0 }) { CGEvent.tapEnable(tap: port.port, enable: true) }
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
        let outcome = matcher.withLock { $0.handle(keyEvent) }
        if let dictationEvent = outcome.event {
            DispatchQueue.main.async { [onEvent] in
                MainActor.assumeIsolated { onEvent(dictationEvent) }
            }
        }
        return outcome.swallow ? nil : Unmanaged.passUnretained(event)
    }
}
