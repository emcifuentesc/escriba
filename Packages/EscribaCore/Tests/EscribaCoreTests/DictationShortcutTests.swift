import CoreGraphics
import Foundation
import Testing
@testable import EscribaCore

private let nonCoalesced: UInt64 = 0x100
private let shift: UInt64 = 0x2_0000
private let control: UInt64 = 0x4_0000
private let option: UInt64 = 0x8_0000
private let command: UInt64 = 0x10_0000
private let leftControl: UInt64 = 0x01
private let leftOption: UInt64 = 0x20
private let rightOption: UInt64 = 0x40

private let space: UInt16 = 49
private let letterD: UInt16 = 2

private func combination(_ keyCode: UInt16, _ modifiers: Modifiers) throws -> KeyCombination {
    try KeyCombination(keyCode: keyCode, modifiers: modifiers)
}

/// Feeds events in order and collects the hotkey events and which events were swallowed.
private func run(_ shortcut: DictationShortcut, _ events: [KeyEvent]) -> [ShortcutMatcher.Outcome] {
    var matcher = ShortcutMatcher(shortcut: shortcut)
    return events.map { matcher.handle($0) }
}

private func passed(_ event: DictationEvent? = nil) -> ShortcutMatcher.Outcome {
    ShortcutMatcher.Outcome(event: event, swallow: false)
}

private func swallowed(_ event: DictationEvent? = nil) -> ShortcutMatcher.Outcome {
    ShortcutMatcher.Outcome(event: event, swallow: true)
}

struct ModifierKeyShortcutTests {
    @Test func rightOptionPressAndRelease() {
        #expect(run(.modifierKey(.rightOption), [
            .flagsChanged(keyCode: 61, flags: option | rightOption | nonCoalesced),
            .flagsChanged(keyCode: 61, flags: nonCoalesced),
        ]) == [passed(.hotkeyDown), passed(.hotkeyUp)])
    }

    @Test func rightOptionReleasedWhileLeftOptionStillHeld() {
        #expect(run(.modifierKey(.rightOption), [
            .flagsChanged(keyCode: 61, flags: option | leftOption | nonCoalesced),
        ]) == [passed(.hotkeyUp)])
    }

    @Test func otherModifiersAreIgnored() {
        #expect(run(.modifierKey(.rightOption), [
            .flagsChanged(keyCode: 58, flags: option | leftOption | nonCoalesced),
            .flagsChanged(keyCode: 56, flags: shift | 0x02 | nonCoalesced),
        ]) == [passed(), passed()])
    }

    @Test func anyKeyIsAnotherKeyAndIsNeverSwallowed() {
        #expect(run(.modifierKey(.rightOption), [
            .keyDown(keyCode: letterD, flags: option | rightOption, isRepeat: false),
            .keyUp(keyCode: letterD, flags: option | rightOption),
        ]) == [passed(.otherKeyDown), passed()])
    }

    @Test func fnIsMatchedByItsKeyCode() {
        #expect(run(.modifierKey(.function), [
            .flagsChanged(keyCode: 63, flags: 0x80_0000 | nonCoalesced),
            .flagsChanged(keyCode: 63, flags: nonCoalesced),
        ]) == [passed(.hotkeyDown), passed(.hotkeyUp)])
    }
}

struct CombinationShortcutTests {
    private let controlOptionSpace: DictationShortcut

    init() throws {
        controlOptionSpace = .combination(try combination(space, [.control, .option]))
    }

    @Test func pressAndReleaseTheKeyAreSwallowed() {
        #expect(run(controlOptionSpace, [
            .flagsChanged(keyCode: 59, flags: control | leftControl),
            .flagsChanged(keyCode: 58, flags: control | leftControl | option | leftOption),
            .keyDown(keyCode: space, flags: control | option, isRepeat: false),
            .keyUp(keyCode: space, flags: control | option),
            .flagsChanged(keyCode: 58, flags: control | leftControl),
            .flagsChanged(keyCode: 59, flags: 0),
        ]) == [passed(), passed(), swallowed(.hotkeyDown), swallowed(.hotkeyUp), passed(), passed()])
    }

    @Test func autoRepeatWhileHeldIsSwallowedWithoutPressingAgain() {
        #expect(run(controlOptionSpace, [
            .keyDown(keyCode: space, flags: control | option, isRepeat: false),
            .keyDown(keyCode: space, flags: control | option, isRepeat: true),
            .keyDown(keyCode: space, flags: control | option, isRepeat: true),
            .keyUp(keyCode: space, flags: control | option),
        ]) == [swallowed(.hotkeyDown), swallowed(), swallowed(), swallowed(.hotkeyUp)])
    }

    @Test func lettingGoOfAModifierFirstEndsThePressAndKeepsSwallowingTheKey() {
        #expect(run(controlOptionSpace, [
            .keyDown(keyCode: space, flags: control | option, isRepeat: false),
            .flagsChanged(keyCode: 58, flags: control | leftControl),
            .keyDown(keyCode: space, flags: control, isRepeat: true),
            .keyUp(keyCode: space, flags: control),
            .keyDown(keyCode: space, flags: 0, isRepeat: false),
        ]) == [swallowed(.hotkeyDown), passed(.hotkeyUp), swallowed(), swallowed(), passed(.otherKeyDown)])
    }

    @Test func aMissedReleaseDoesNotStopTheNextPress() {
        #expect(run(controlOptionSpace, [
            .keyDown(keyCode: space, flags: control | option, isRepeat: false),
            .flagsChanged(keyCode: 59, flags: option | leftOption),
            .keyDown(keyCode: space, flags: control | option, isRepeat: false),
        ]) == [swallowed(.hotkeyDown), passed(.hotkeyUp), swallowed(.hotkeyDown)])
    }

    @Test func doubleTapWhileTheModifiersStayDown() {
        #expect(run(controlOptionSpace, [
            .keyDown(keyCode: space, flags: control | option, isRepeat: false),
            .keyUp(keyCode: space, flags: control | option),
            .keyDown(keyCode: space, flags: control | option, isRepeat: false),
            .keyUp(keyCode: space, flags: control | option),
        ]) == [swallowed(.hotkeyDown), swallowed(.hotkeyUp), swallowed(.hotkeyDown), swallowed(.hotkeyUp)])
    }

    @Test func addingAModifierWhileHeldKeepsThePress() {
        #expect(run(controlOptionSpace, [
            .keyDown(keyCode: space, flags: control | option, isRepeat: false),
            .flagsChanged(keyCode: 56, flags: control | option | shift),
            .keyUp(keyCode: space, flags: control | option | shift),
        ]) == [swallowed(.hotkeyDown), passed(), swallowed(.hotkeyUp)])
    }

    @Test func theKeyWithOtherModifiersIsTypedNormally() {
        #expect(run(controlOptionSpace, [
            .keyDown(keyCode: space, flags: 0, isRepeat: false),
            .keyUp(keyCode: space, flags: 0),
            .keyDown(keyCode: space, flags: control | option | command, isRepeat: false),
            .keyDown(keyCode: space, flags: control, isRepeat: false),
        ]) == [passed(.otherKeyDown), passed(), passed(.otherKeyDown), passed(.otherKeyDown)])
    }

    @Test func anotherKeyWhileHeldPassesThroughAsAnotherKey() {
        #expect(run(controlOptionSpace, [
            .keyDown(keyCode: space, flags: control | option, isRepeat: false),
            .keyDown(keyCode: letterD, flags: control | option, isRepeat: false),
            .keyUp(keyCode: letterD, flags: control | option),
        ]) == [swallowed(.hotkeyDown), passed(.otherKeyDown), passed()])
    }

    @Test func fnAddedByMacOSToArrowKeysDoesNotMatter() throws {
        let shortcut = DictationShortcut.combination(try combination(126, [.command, .option]))
        #expect(run(shortcut, [
            .keyDown(keyCode: 126, flags: command | option | 0x80_0000 | 0x20_0000, isRepeat: false),
        ]) == [swallowed(.hotkeyDown)])
    }

    @Test func clearingTheShortcutStopsMatching() {
        var matcher = ShortcutMatcher(shortcut: controlOptionSpace)
        matcher.shortcut = nil
        #expect(matcher.handle(.keyDown(keyCode: space, flags: control | option, isRepeat: false)) == passed())
    }
}

struct KeyCombinationTests {
    @Test func needsCommandControlOrOption() {
        #expect(throws: ShortcutRejection.needsCommandControlOrOption) { try combination(letterD, []) }
        #expect(throws: ShortcutRejection.needsCommandControlOrOption) { try combination(letterD, [.shift]) }
        #expect(throws: Never.self) { try combination(letterD, [.command, .shift]) }
    }

    @Test func aModifierIsNotTheKey() {
        #expect(throws: ShortcutRejection.needsAKey) { try combination(61, [.control]) }
        #expect(throws: ShortcutRejection.needsAKey) { try combination(57, [.control]) }
    }

    @MainActor @Test func titlesInMenuOrder() throws {
        #expect(try combination(space, [.option, .control]).title == "⌃⌥Space")
        #expect(try combination(126, [.command, .shift, .control, .option]).title == "⌃⌥⇧⌘↑")
        #expect(DictationShortcut.modifierKey(.rightOption).title == "Right ⌥")
        #expect(DictationShortcut.modifierKey(.function).title == "fn")
    }

    @Test func decodingRejectsACombinationThatCouldNotBeRecorded() {
        let json = Data(#"{"combination":{"_0":{"keyCode":2,"modifiers":4}}}"#.utf8)
        #expect(throws: ShortcutRejection.needsCommandControlOrOption) {
            try JSONDecoder().decode(DictationShortcut.self, from: json)
        }
    }
}

struct ShortcutRecorderTests {
    private let languageShortcut: KeyCombination

    init() throws {
        languageShortcut = try combination(37, [.control, .option])
    }

    private func record(_ events: [KeyEvent], allowsModifierKey: Bool = true) -> [ShortcutRecorder.Outcome?] {
        var recorder = ShortcutRecorder(allowsModifierKey: allowsModifierKey, taken: [languageShortcut: "switch the language"])
        return events.map { recorder.handle($0) }
    }

    @Test func aModifierPressedAndLetGoAlone() {
        #expect(record([
            .flagsChanged(keyCode: 61, flags: option | rightOption),
            .flagsChanged(keyCode: 61, flags: 0),
        ]) == [nil, .recorded(.modifierKey(.rightOption))])
    }

    @Test func leftAndRightAreToldApart() {
        #expect(record([
            .flagsChanged(keyCode: 58, flags: option | leftOption),
            .flagsChanged(keyCode: 58, flags: 0),
        ]).last == .recorded(.modifierKey(.leftOption)))
    }

    @Test func twoModifiersTogetherRecordNothing() {
        #expect(record([
            .flagsChanged(keyCode: 59, flags: control | leftControl),
            .flagsChanged(keyCode: 58, flags: control | leftControl | option | leftOption),
            .flagsChanged(keyCode: 58, flags: control | leftControl),
            .flagsChanged(keyCode: 59, flags: 0),
        ]) == [nil, nil, nil, nil])
    }

    @Test func aCombination() throws {
        #expect(record([
            .flagsChanged(keyCode: 59, flags: control | leftControl),
            .flagsChanged(keyCode: 58, flags: control | leftControl | option | leftOption),
            .keyDown(keyCode: space, flags: control | option, isRepeat: false),
            .keyUp(keyCode: space, flags: control | option),
            .flagsChanged(keyCode: 58, flags: control | leftControl),
            .flagsChanged(keyCode: 59, flags: 0),
        ]) == [nil, nil, .recorded(.combination(try combination(space, [.control, .option]))), nil, nil, nil])
    }

    @Test func aModifierUsedInACombinationIsNotRecordedAlone() {
        #expect(record([
            .flagsChanged(keyCode: 61, flags: option | rightOption),
            .keyDown(keyCode: space, flags: option, isRepeat: false),
            .flagsChanged(keyCode: 61, flags: 0),
        ]).last == .some(nil))
    }

    @Test func bareKeysAndShiftOnlyAreRejected() {
        #expect(record([.keyDown(keyCode: letterD, flags: 0, isRepeat: false)]) == [.rejected(.needsCommandControlOrOption)])
        #expect(record([.keyDown(keyCode: letterD, flags: shift, isRepeat: false)]) == [.rejected(.needsCommandControlOrOption)])
    }

    @Test func theLanguageShortcutIsTaken() {
        #expect(record([.keyDown(keyCode: 37, flags: control | option, isRepeat: false)])
            == [.rejected(.taken(by: "switch the language"))])
    }

    @Test func escapeAloneCancels() {
        #expect(record([.keyDown(keyCode: 53, flags: 0, isRepeat: false)]) == [.cancelled])
    }

    @Test func aModifierAloneIsRejectedWhereOnlyCombinationsCount() {
        #expect(record([
            .flagsChanged(keyCode: 61, flags: option | rightOption),
            .flagsChanged(keyCode: 61, flags: 0),
        ], allowsModifierKey: false).last == .rejected(.needsAKey))
    }
}

struct DictationSettingsTests {
    private func defaults(_ name: String) throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func defaultsToRightCommandAndRemembers() throws {
        let defaults = try defaults("DictationSettingsTests.remembers")
        let settings = DictationSettings(defaults: defaults)
        #expect(settings.shortcut == .modifierKey(.rightCommand))

        let shortcut = DictationShortcut.combination(try combination(space, [.control, .option]))
        settings.shortcut = shortcut
        #expect(DictationSettings(defaults: defaults).shortcut == shortcut)
    }

    @Test func migratesTheModifierKeyChosenBeforeRecording() throws {
        let defaults = try defaults("DictationSettingsTests.migrates")
        defaults.set("rightCommand", forKey: "dictation.hotkey")
        let settings = DictationSettings(defaults: defaults)
        #expect(settings.shortcut == .modifierKey(.rightCommand))

        settings.shortcut = .modifierKey(.function)
        #expect(defaults.object(forKey: "dictation.hotkey") == nil)
        #expect(DictationSettings(defaults: defaults).shortcut == .modifierKey(.function))
    }

    @Test func aDamagedValueFallsBackToTheDefault() throws {
        let defaults = try defaults("DictationSettingsTests.damaged")
        defaults.set(Data("nonsense".utf8), forKey: "dictation.shortcut")
        #expect(DictationSettings(defaults: defaults).shortcut == .default)
    }
}

@MainActor struct HotkeyTapThreadTests {
    /// macOS calls the tap on the monitor's own thread, never the main one. Builds the key event without posting it.
    @Test(.timeLimit(.minutes(1))) func theTapReceivesKeysOffTheMainThreadAndReportsOnMain() async throws {
        let shortcut = DictationShortcut.combination(try combination(space, [.control, .option]))
        let received = AsyncStream.makeStream(of: (DictationEvent, Bool).self)
        let tap = Tap(matcher: ShortcutMatcher(shortcut: shortcut)) { event in
            received.continuation.yield((event, Thread.isMainThread))
        }
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: space, keyDown: true))
        event.flags = CGEventFlags(rawValue: control | option)
        let userInfo = Unmanaged.passUnretained(tap).toOpaque()

        let swallowed = await withCheckedContinuation { continuation in
            Thread {
                let result = receiveTapEvent(proxy: OpaquePointer(bitPattern: 1)!, type: .keyDown, event: event, userInfo: userInfo)
                continuation.resume(returning: result == nil)
            }.start()
        }

        #expect(swallowed)
        var iterator = received.stream.makeAsyncIterator()
        let (dictationEvent, onMain) = try #require(await iterator.next())
        #expect(dictationEvent == .hotkeyDown)
        #expect(onMain)
    }
}
