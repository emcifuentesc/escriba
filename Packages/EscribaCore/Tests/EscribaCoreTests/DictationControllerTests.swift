import Foundation
import Testing
@testable import EscribaCore

struct DictationControllerTests {
    @Test func holdStartsListeningWithTheIndicator() {
        var controller = DictationController()

        #expect(controller.handle(.hotkeyDown) == [.showIndicator, .startCapture])
        #expect(controller.state == .listening)
    }

    @Test func releaseTranscribesInTheActiveLanguage() {
        var controller = DictationController(activeLanguage: .spanish)
        _ = controller.handle(.hotkeyDown)

        #expect(controller.handle(.hotkeyUp) == [.hideIndicator, .stopCaptureAndTranscribe(.spanish)])
        #expect(controller.state == .transcribing)
    }

    @Test func transcribedTextIsInsertedTrimmed() {
        var controller = DictationController()
        _ = controller.handle(.hotkeyDown)
        _ = controller.handle(.hotkeyUp)

        #expect(controller.handle(.transcribed(" Hello there.\n")) == [.insert("Hello there.")])
        #expect(controller.state == .idle)
    }

    @Test(arguments: ["", "  \n"])
    func silenceInsertsNothing(text: String) {
        var controller = DictationController()
        _ = controller.handle(.hotkeyDown)
        _ = controller.handle(.hotkeyUp)

        #expect(controller.handle(.transcribed(text)).isEmpty)
        #expect(controller.state == .idle)
    }

    @Test func failedTranscriptionReturnsToIdle() {
        var controller = DictationController()
        _ = controller.handle(.hotkeyDown)
        _ = controller.handle(.hotkeyUp)

        #expect(controller.handle(.transcriptionFailed).isEmpty)
        #expect(controller.state == .idle)
    }

    @Test func anotherKeyWhileHoldingCancelsWithoutTranscribing() {
        var controller = DictationController()
        _ = controller.handle(.hotkeyDown)

        #expect(controller.handle(.otherKeyDown) == [.hideIndicator, .cancelCapture])
        #expect(controller.state == .idle)
        #expect(controller.handle(.hotkeyUp).isEmpty)
    }

    @Test func microphoneFailureHidesTheIndicator() {
        var controller = DictationController()
        _ = controller.handle(.hotkeyDown)

        #expect(controller.handle(.captureFailed) == [.hideIndicator])
        #expect(controller.state == .idle)
    }

    @Test(arguments: [
        (DictationState.idle, DictationEvent.hotkeyUp),
        (.idle, .otherKeyDown),
        (.idle, .transcribed("late")),
        (.idle, .transcriptionFailed),
        (.idle, .captureFailed),
        (.listening, .hotkeyDown),
        (.listening, .transcribed("early")),
        (.transcribing, .hotkeyDown),
        (.transcribing, .hotkeyUp),
        (.transcribing, .otherKeyDown),
    ])
    func strayEventsChangeNothing(state: DictationState, event: DictationEvent) {
        var controller = DictationController.in(state)

        #expect(controller.handle(event).isEmpty)
        #expect(controller.state == state)
    }
}

extension DictationController {
    static func `in`(_ state: DictationState) -> DictationController {
        var controller = DictationController()
        switch state {
        case .idle:
            break
        case .listening:
            _ = controller.handle(.hotkeyDown)
        case .transcribing:
            _ = controller.handle(.hotkeyDown)
            _ = controller.handle(.hotkeyUp)
        }
        return controller
    }
}

struct DictationHotkeyTests {
    private let nonCoalesced: UInt64 = 0x100
    private let alternate: UInt64 = 0x8_0000

    @Test func rightOptionPressAndRelease() {
        #expect(DictationHotkey.rightOption.event(keyCode: 61, flags: alternate | 0x40 | nonCoalesced) == .hotkeyDown)
        #expect(DictationHotkey.rightOption.event(keyCode: 61, flags: nonCoalesced) == .hotkeyUp)
    }

    @Test func rightOptionReleasedWhileLeftOptionStillHeld() {
        #expect(DictationHotkey.rightOption.event(keyCode: 61, flags: alternate | 0x20 | nonCoalesced) == .hotkeyUp)
    }

    @Test func otherModifiersAreIgnored() {
        #expect(DictationHotkey.rightOption.event(keyCode: 58, flags: alternate | 0x20 | nonCoalesced) == nil)
        #expect(DictationHotkey.rightOption.event(keyCode: 56, flags: 0x2_0000 | 0x02 | nonCoalesced) == nil)
    }

    @Test func settingsDefaultToRightOptionAndRemember() throws {
        let defaults = try #require(UserDefaults(suiteName: "DictationHotkeyTests"))
        defaults.removePersistentDomain(forName: "DictationHotkeyTests")
        let settings = DictationSettings(defaults: defaults)

        #expect(settings.hotkey == .rightOption)
        settings.hotkey = .rightCommand
        #expect(DictationSettings(defaults: defaults).hotkey == .rightCommand)
    }
}
