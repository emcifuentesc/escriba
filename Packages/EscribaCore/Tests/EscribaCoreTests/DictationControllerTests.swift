import Foundation
import Testing
@testable import EscribaCore

/// A controller driven by a hand-advanced clock.
struct Timeline {
    var controller = DictationController()
    var now = ContinuousClock.now

    var state: DictationState { controller.state }

    mutating func send(_ event: DictationEvent, after delay: Duration = .zero) -> [DictationEffect] {
        now += delay
        return controller.handle(event, at: now)
    }

    static let hold = Duration.seconds(2)
    static let tap = Duration.milliseconds(100)

    static func `in`(_ state: DictationState) -> Timeline {
        var timeline = Timeline()
        switch state {
        case .idle:
            break
        case .holding:
            _ = timeline.send(.hotkeyDown)
        case .tapped:
            _ = timeline.send(.hotkeyDown)
            _ = timeline.send(.hotkeyUp, after: tap)
        case .locked:
            _ = timeline.send(.hotkeyDown)
            _ = timeline.send(.hotkeyUp, after: tap)
            _ = timeline.send(.hotkeyDown, after: tap)
        case .transcribing:
            _ = timeline.send(.hotkeyDown)
            _ = timeline.send(.hotkeyUp, after: hold)
        }
        return timeline
    }
}

struct DictationControllerTests {
    @Test func holdStartsListeningWithTheIndicator() {
        var timeline = Timeline()

        #expect(timeline.send(.hotkeyDown) == [.showIndicator(.holding), .startCapture])
        #expect(timeline.state == .holding(since: timeline.now))
    }

    @Test func releaseAfterAHoldTranscribes() {
        var timeline = Timeline.in(.holding(since: .now))

        #expect(timeline.send(.hotkeyUp, after: Timeline.hold) == [.hideIndicator, .stopCaptureAndTranscribe])
        #expect(timeline.state == .transcribing)
    }

    @Test func releaseRightAtTheLongestTapIsAHold() {
        var timeline = Timeline.in(.holding(since: .now))

        #expect(timeline.send(.hotkeyUp, after: DictationController.longestTap) == [.hideIndicator, .stopCaptureAndTranscribe])
    }

    @Test func quickReleaseWaitsForASecondTapWhileStillListening() {
        var timeline = Timeline.in(.holding(since: .now))

        #expect(timeline.send(.hotkeyUp, after: Timeline.tap) == [.startTapWindow])
        #expect(timeline.state == .tapped(at: timeline.now))
    }

    @Test func doubleTapLocksListeningOn() {
        var timeline = Timeline.in(.tapped(at: .now))

        #expect(timeline.send(.hotkeyDown, after: Timeline.tap) == [.showIndicator(.locked)])
        #expect(timeline.state == .locked)
        #expect(timeline.send(.hotkeyUp, after: Timeline.hold).isEmpty)
        #expect(timeline.state == .locked)
    }

    @Test func secondPressRightAtTheGapStillLocks() {
        var timeline = Timeline.in(.tapped(at: .now))

        #expect(timeline.send(.hotkeyDown, after: DictationController.doubleTapGap) == [.showIndicator(.locked)])
    }

    @Test func nextTapWhileLockedCommits() {
        var timeline = Timeline.in(.locked)

        #expect(timeline.send(.hotkeyDown, after: .seconds(10)) == [.hideIndicator, .stopCaptureAndTranscribe])
        #expect(timeline.state == .transcribing)
        #expect(timeline.send(.hotkeyUp, after: Timeline.tap).isEmpty)
        #expect(timeline.send(.transcribed("Hola.")) == [.insert("Hola.")])
        #expect(timeline.state == .idle)
    }

    @Test func singleTapIsDiscardedOnceTheWindowRunsOut() {
        var timeline = Timeline.in(.tapped(at: .now))

        #expect(timeline.send(.tapWindowElapsed, after: DictationController.doubleTapGap) == [.hideIndicator, .cancelCapture])
        #expect(timeline.state == .idle)
    }

    @Test func pressAfterAMissedWindowStartsAFreshHold() {
        var timeline = Timeline.in(.tapped(at: .now))

        #expect(timeline.send(.hotkeyDown, after: .seconds(1)) == [.cancelCapture, .showIndicator(.holding), .startCapture])
        #expect(timeline.state == .holding(since: timeline.now))
    }

    @Test func anotherKeyBetweenTapsCancels() {
        var timeline = Timeline.in(.tapped(at: .now))

        #expect(timeline.send(.otherKeyDown) == [.hideIndicator, .cancelCapture])
        #expect(timeline.state == .idle)
    }

    @Test func typingWhileLockedKeepsListening() {
        var timeline = Timeline.in(.locked)

        #expect(timeline.send(.otherKeyDown).isEmpty)
        #expect(timeline.state == .locked)
    }

    @Test func transcribedTextIsInsertedTrimmed() {
        var timeline = Timeline.in(.transcribing)

        #expect(timeline.send(.transcribed(" Hello there.\n")) == [.insert("Hello there.")])
        #expect(timeline.state == .idle)
    }

    @Test(arguments: ["", "  \n"])
    func silenceInsertsNothing(text: String) {
        var timeline = Timeline.in(.transcribing)

        #expect(timeline.send(.transcribed(text)).isEmpty)
        #expect(timeline.state == .idle)
    }

    @Test func failedTranscriptionReturnsToIdle() {
        var timeline = Timeline.in(.transcribing)

        #expect(timeline.send(.transcriptionFailed).isEmpty)
        #expect(timeline.state == .idle)
    }

    @Test func anotherKeyWhileHoldingCancelsWithoutTranscribing() {
        var timeline = Timeline.in(.holding(since: .now))

        #expect(timeline.send(.otherKeyDown) == [.hideIndicator, .cancelCapture])
        #expect(timeline.state == .idle)
        #expect(timeline.send(.hotkeyUp, after: Timeline.hold).isEmpty)
    }

    @Test(arguments: [DictationState.holding(since: .now), .tapped(at: .now), .locked])
    func microphoneFailureHidesTheIndicator(state: DictationState) {
        var timeline = Timeline.in(state)

        #expect(timeline.send(.captureFailed) == [.hideIndicator])
        #expect(timeline.state == .idle)
    }

    @Test(arguments: [
        (DictationState.idle, DictationEvent.hotkeyUp),
        (.idle, .otherKeyDown),
        (.idle, .tapWindowElapsed),
        (.idle, .transcribed("late")),
        (.idle, .transcriptionFailed),
        (.idle, .captureFailed),
        (.holding(since: .now), .hotkeyDown),
        (.holding(since: .now), .tapWindowElapsed),
        (.holding(since: .now), .transcribed("early")),
        (.tapped(at: .now), .hotkeyUp),
        (.tapped(at: .now), .transcribed("early")),
        (.locked, .hotkeyUp),
        (.locked, .tapWindowElapsed),
        (.locked, .transcribed("early")),
        (.transcribing, .hotkeyDown),
        (.transcribing, .hotkeyUp),
        (.transcribing, .otherKeyDown),
        (.transcribing, .tapWindowElapsed),
    ])
    func strayEventsChangeNothing(state: DictationState, event: DictationEvent) {
        var timeline = Timeline.in(state)
        let before = timeline.state

        #expect(timeline.send(event).isEmpty)
        #expect(timeline.state == before)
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
