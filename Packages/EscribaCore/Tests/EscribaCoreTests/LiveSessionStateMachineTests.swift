import Foundation
import Testing
@testable import EscribaCore

/// A Live Session driven by a hand-advanced clock, with a 5-minute silence timeout and a 30-second grace.
struct SessionTimeline {
    var session = LiveSession(silenceTimeout: .seconds(300), silenceGrace: .seconds(30), silenceThreshold: 0.01)
    let start = ContinuousClock.now
    lazy var now = start

    var state: LiveSessionState { session.state }

    static let sound = TrackLevels(microphone: 0, sourceApp: 0.2)
    static let quiet = TrackLevels(microphone: 0.005, sourceApp: 0.001)

    @discardableResult
    mutating func send(_ event: LiveSessionEvent, after delay: Duration = .zero) -> [LiveSessionEffect] {
        now += delay
        return session.handle(event, at: now)
    }

    /// Ticks quietly once a second for `duration`, returning every effect along the way.
    mutating func quietTicks(for duration: Duration) -> [LiveSessionEffect] {
        var effects: [LiveSessionEffect] = []
        for _ in 0..<Int(duration.components.seconds) {
            effects += send(.tick(Self.quiet), after: .seconds(1))
        }
        return effects
    }

    static func recording() -> SessionTimeline {
        var timeline = SessionTimeline()
        timeline.send(.start)
        return timeline
    }

    /// Recording with the silence warning showing, after exactly the timeout of quiet ticks.
    static func warning() -> SessionTimeline {
        var timeline = recording()
        _ = timeline.quietTicks(for: .seconds(300))
        return timeline
    }
}

struct LiveSessionStateMachineTests {
    @Test func startRecordsAndBeginsCapture() {
        var timeline = SessionTimeline()
        #expect(timeline.send(.start) == [.beginCapture])
        #expect(timeline.state == .recording(since: timeline.start, recordedBefore: .zero, silence: .quiet(since: timeline.start)))
    }

    @Test func aFailedStartReturnsToIdle() {
        var timeline = SessionTimeline.recording()
        #expect(timeline.send(.startFailed) == [])
        #expect(timeline.state == .idle)
    }

    @Test func pauseStopsCaptureAndKeepsTheRecordedTime() {
        var timeline = SessionTimeline.recording()
        #expect(timeline.send(.pause, after: .seconds(90)) == [.pauseCapture])
        #expect(timeline.state == .paused(recorded: .seconds(90)))
        #expect(timeline.session.recorded(at: timeline.now + .seconds(600)) == .seconds(90))
    }

    @Test func resumeRestartsCaptureAndPausedTimeIsNotRecorded() {
        var timeline = SessionTimeline.recording()
        timeline.send(.pause, after: .seconds(90))
        #expect(timeline.send(.resume, after: .seconds(600)) == [.resumeCapture])
        let resumed = timeline.now
        #expect(timeline.state == .recording(since: resumed, recordedBefore: .seconds(90), silence: .quiet(since: resumed)))
        timeline.send(.pause, after: .seconds(10))
        #expect(timeline.state == .paused(recorded: .seconds(100)))
    }

    @Test func stopWhileRecordingFinishesTheTracks() {
        var timeline = SessionTimeline.recording()
        #expect(timeline.send(.stop, after: .seconds(5)) == [.finishCapture])
        #expect(timeline.state == .stopping)
    }

    @Test func stopWhilePausedFinishesTheTracks() {
        var timeline = SessionTimeline.recording()
        timeline.send(.pause, after: .seconds(5))
        #expect(timeline.send(.stop, after: .seconds(5)) == [.finishCapture])
        #expect(timeline.state == .stopping)
    }

    @Test func aFailedResumeKeepsAndFinalizesWhatWasRecorded() {
        var timeline = SessionTimeline.recording()
        timeline.send(.pause, after: .seconds(5))
        timeline.send(.resume, after: .seconds(5))
        #expect(timeline.send(.resumeFailed) == [.finishCapture])
        #expect(timeline.state == .stopping)
    }

    @Test func finishedTracksAreFinalizedThenTheSessionIsIdle() {
        var timeline = SessionTimeline.recording()
        timeline.send(.stop, after: .seconds(5))
        #expect(timeline.send(.tracksFinished) == [.finalize])
        #expect(timeline.state == .finalizing(progress: 0))
        timeline.send(.finalizeProgress(0.4))
        timeline.send(.finalizeProgress(0.2))
        #expect(timeline.state == .finalizing(progress: 0.4))
        #expect(timeline.send(.finalizeFinished) == [])
        #expect(timeline.state == .idle)
    }

    @Test(arguments: [false, true])
    func aFailureWhileStoppingOrFinalizingReturnsToIdle(finalizing: Bool) {
        var timeline = SessionTimeline.recording()
        timeline.send(.stop)
        if finalizing { timeline.send(.tracksFinished) }
        #expect(timeline.send(.failed) == [])
        #expect(timeline.state == .idle)
    }

    @Test func sustainedSilenceWarnsThenStops() {
        var timeline = SessionTimeline.recording()
        #expect(timeline.quietTicks(for: .seconds(299)) == [])
        let warnedAt = timeline.now + .seconds(1)
        #expect(timeline.quietTicks(for: .seconds(1)) == [.showSilenceWarning(until: warnedAt + .seconds(30))])
        #expect(timeline.quietTicks(for: .seconds(29)) == [])
        #expect(timeline.quietTicks(for: .seconds(1)) == [.hideSilenceWarning, .finishCapture])
        #expect(timeline.state == .stopping)
    }

    @Test func soundOnEitherTrackRestartsTheSilenceCount() {
        var timeline = SessionTimeline.recording()
        _ = timeline.quietTicks(for: .seconds(200))
        #expect(timeline.send(.tick(TrackLevels(microphone: 0.3, sourceApp: 0)), after: .seconds(1)) == [])
        #expect(timeline.quietTicks(for: .seconds(299)) == [])
        #expect(timeline.quietTicks(for: .seconds(1)).count == 1)
    }

    @Test func soundDuringTheWarningCancelsIt() {
        var timeline = SessionTimeline.warning()
        #expect(timeline.send(.tick(SessionTimeline.sound), after: .seconds(10)) == [.hideSilenceWarning])
        #expect(timeline.state == .recording(since: timeline.start, recordedBefore: .zero, silence: .quiet(since: timeline.now)))
        #expect(timeline.quietTicks(for: .seconds(299)) == [])
    }

    @Test func keepRecordingDuringTheWarningCancelsIt() {
        var timeline = SessionTimeline.warning()
        #expect(timeline.send(.keepRecording, after: .seconds(10)) == [.hideSilenceWarning])
        let kept = timeline.now
        #expect(timeline.state == .recording(since: timeline.start, recordedBefore: .zero, silence: .quiet(since: kept)))
        #expect(timeline.quietTicks(for: .seconds(299)) == [])
        #expect(timeline.quietTicks(for: .seconds(1)) == [.showSilenceWarning(until: kept + .seconds(330))])
    }

    @Test func keepRecordingWithoutAWarningDoesNothing() {
        var timeline = SessionTimeline.recording()
        let before = timeline.state
        #expect(timeline.send(.keepRecording, after: .seconds(10)) == [])
        #expect(timeline.state == before)
    }

    @Test func pauseDuringTheWarningHidesItAndResumeCountsSilenceAfresh() {
        var timeline = SessionTimeline.warning()
        #expect(timeline.send(.pause, after: .seconds(10)) == [.hideSilenceWarning, .pauseCapture])
        #expect(timeline.state == .paused(recorded: .seconds(310)))
        #expect(timeline.quietTicks(for: .seconds(60)) == [])
        timeline.send(.resume, after: .seconds(600))
        #expect(timeline.quietTicks(for: .seconds(299)) == [])
        #expect(timeline.quietTicks(for: .seconds(1)).count == 1)
    }

    @Test func pauseInTheSilenceCountdownForgetsTheSilenceSoFar() {
        var timeline = SessionTimeline.recording()
        _ = timeline.quietTicks(for: .seconds(250))
        #expect(timeline.send(.pause) == [.pauseCapture])
        timeline.send(.resume, after: .seconds(60))
        #expect(timeline.quietTicks(for: .seconds(299)) == [])
        #expect(timeline.quietTicks(for: .seconds(1)).count == 1)
    }

    @Test func stopDuringTheWarningHidesIt() {
        var timeline = SessionTimeline.warning()
        #expect(timeline.send(.stop, after: .seconds(5)) == [.hideSilenceWarning, .finishCapture])
        #expect(timeline.state == .stopping)
    }

    @Test func ticksOutsideRecordingAreIgnored() {
        var timeline = SessionTimeline.recording()
        timeline.send(.pause)
        #expect(timeline.quietTicks(for: .seconds(400)) == [])
        timeline.send(.stop)
        #expect(timeline.quietTicks(for: .seconds(400)) == [])
        #expect(timeline.state == .stopping)
    }

    @Test(arguments: [
        LiveSessionEvent.pause, .resume, .resumeFailed, .stop, .startFailed, .keepRecording, .tick(.silent),
        .tracksFinished, .finalizeProgress(0.5), .finalizeFinished, .failed,
    ])
    func idleIgnoresEverythingButStartAndRecover(_ event: LiveSessionEvent) {
        var timeline = SessionTimeline()
        #expect(timeline.send(event, after: .seconds(1)) == [])
        #expect(timeline.state == .idle)
    }

    @Test(arguments: [LiveSessionEvent.start, .recover, .resume, .tracksFinished, .finalizeFinished, .failed])
    func recordingIgnoresEventsMeantForOtherStates(_ event: LiveSessionEvent) {
        var timeline = SessionTimeline.recording()
        let before = timeline.state
        #expect(timeline.send(event, after: .seconds(1)) == [])
        #expect(timeline.state == before)
    }

    @Test(arguments: [LiveSessionEvent.start, .recover, .pause, .resumeFailed, .startFailed, .keepRecording, .tracksFinished, .failed])
    func pausedIgnoresEventsMeantForOtherStates(_ event: LiveSessionEvent) {
        var timeline = SessionTimeline.recording()
        timeline.send(.pause, after: .seconds(3))
        #expect(timeline.send(event, after: .seconds(1)) == [])
        #expect(timeline.state == .paused(recorded: .seconds(3)))
    }

    @Test(arguments: [LiveSessionEvent.start, .recover, .pause, .resume, .stop, .keepRecording, .finalizeFinished])
    func stoppingIgnoresTheUser(_ event: LiveSessionEvent) {
        var timeline = SessionTimeline.recording()
        timeline.send(.stop)
        #expect(timeline.send(event) == [])
        #expect(timeline.state == .stopping)
    }

    @Test(arguments: [LiveSessionEvent.start, .recover, .pause, .resume, .stop, .keepRecording, .tracksFinished])
    func finalizingIgnoresTheUser(_ event: LiveSessionEvent) {
        var timeline = SessionTimeline.recording()
        timeline.send(.stop)
        timeline.send(.tracksFinished)
        #expect(timeline.send(event) == [])
        #expect(timeline.state == .finalizing(progress: 0))
    }

    @Test func recoverFinalizesWithoutCapturing() {
        var timeline = SessionTimeline()
        #expect(timeline.send(.recover) == [.finalize])
        #expect(timeline.state == .finalizing(progress: 0))
        #expect(timeline.session.recorded(at: timeline.now) == .zero)
    }

    @Test(arguments: [LiveSessionEvent.finalizeFinished, .failed])
    func aRecoveryEndsIdleWhetherFinalizeSucceedsOrFails(_ end: LiveSessionEvent) {
        var timeline = SessionTimeline()
        timeline.send(.recover)
        timeline.send(.finalizeProgress(0.4))
        #expect(timeline.state == .finalizing(progress: 0.4))
        #expect(timeline.send(end) == [])
        #expect(timeline.state == .idle)
    }

    /// A second Recover, from a double click or a relaunch racing the first, never starts a second Finalize.
    @Test func recoveringWhileFinalizingDoesNothing() {
        var timeline = SessionTimeline()
        timeline.send(.recover)
        timeline.send(.finalizeProgress(0.4))
        #expect(timeline.send(.recover) == [])
        #expect(timeline.state == .finalizing(progress: 0.4))
    }

    @Test func aNewSessionCanStartOnceARecoveryIsDone() {
        var timeline = SessionTimeline()
        timeline.send(.recover)
        timeline.send(.finalizeFinished)
        #expect(timeline.send(.start) == [.beginCapture])
    }
}
