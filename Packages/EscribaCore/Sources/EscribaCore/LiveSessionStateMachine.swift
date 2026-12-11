import Foundation

/// How loud each track of a Live Session was over the last tick: the RMS of its samples, from 0 to 1. A track that
/// delivered no samples is 0.
public struct TrackLevels: Equatable, Sendable {
    public var microphone: Float
    public var sourceApp: Float

    public init(microphone: Float, sourceApp: Float) {
        self.microphone = microphone
        self.sourceApp = sourceApp
    }

    public static let silent = TrackLevels(microphone: 0, sourceApp: 0)
}

/// What the Live Session state machine reacts to: the user, the capture, a periodic tick, and Finalize.
public enum LiveSessionEvent: Equatable, Sendable {
    case start
    /// Finalize a Live Session that was interrupted (a crash, force quit or power loss) from the tracks and Draft
    /// Transcript it left on disk. Nothing is captured.
    case recover
    /// Capture couldn't begin, so nothing was recorded.
    case startFailed
    case pause
    case resume
    /// Capture couldn't restart after a pause; what was recorded before it is kept and Finalized.
    case resumeFailed
    case stop
    /// Sent about once a second while recording, with the levels since the previous tick.
    case tick(TrackLevels)
    /// The user dismissed the silence warning.
    case keepRecording
    /// Both tracks are closed and kept in the Library.
    case tracksFinished
    case finalizeProgress(Double)
    case finalizeFinished
    /// Finishing the tracks or Finalize failed.
    case failed
}

/// How long both tracks have been quiet while recording.
public enum Silence: Equatable, Sendable {
    /// No sound on either track since `since`.
    case quiet(since: ContinuousClock.Instant)
    /// The silence warning is showing; the session stops at `until` unless there is sound or the user keeps it.
    case warning(until: ContinuousClock.Instant)
}

public enum LiveSessionState: Equatable, Sendable {
    case idle
    /// Capturing since `since`, after `recordedBefore` of earlier recording (before the last pause).
    case recording(since: ContinuousClock.Instant, recordedBefore: Duration, silence: Silence)
    /// Nothing is captured. `recorded` is the length of the tracks so far.
    case paused(recorded: Duration)
    /// Waiting for both tracks to reach the disk.
    case stopping
    case finalizing(progress: Double)
}

/// Side effects the state machine asks its host to perform, in order.
public enum LiveSessionEffect: Equatable, Sendable {
    /// Create the tracks and start capturing the Source App and the microphone.
    case beginCapture
    /// Stop both sources but keep the tracks open; paused time is left out of them.
    case pauseCapture
    case resumeCapture
    /// Stop both sources, close the tracks, and keep them in the Library, then deliver `.tracksFinished`.
    case finishCapture
    case showSilenceWarning(until: ContinuousClock.Instant)
    case hideSilenceWarning
    case finalize
}

/// The lifecycle of a **Live Session**: recording, paused, stopping, and Finalize, or straight to Finalize when
/// recovering an interrupted one. Stopped by the user, or after
/// `silenceTimeout` of silence on both tracks followed by a `silenceGrace` warning that sound or the user can cancel.
/// Pure: the caller supplies the time and carries out the effects.
public struct LiveSession: Sendable {
    public static let defaultSilenceTimeout = Duration.seconds(5 * 60)
    public static let defaultSilenceGrace = Duration.seconds(30)
    /// RMS below this (-50 dBFS) counts as silence; speech is usually 20 to 30 dB louder.
    public static let defaultSilenceThreshold: Float = 0.003

    public let silenceTimeout: Duration
    public let silenceGrace: Duration
    public let silenceThreshold: Float
    public private(set) var state: LiveSessionState = .idle

    public init(
        silenceTimeout: Duration = defaultSilenceTimeout,
        silenceGrace: Duration = defaultSilenceGrace,
        silenceThreshold: Float = defaultSilenceThreshold
    ) {
        self.silenceTimeout = silenceTimeout
        self.silenceGrace = silenceGrace
        self.silenceThreshold = silenceThreshold
    }

    /// The length of the tracks so far: recorded time, not counting pauses.
    public func recorded(at now: ContinuousClock.Instant) -> Duration {
        switch state {
        case .recording(let since, let recordedBefore, _): recordedBefore + (now - since)
        case .paused(let recorded): recorded
        case .idle, .stopping, .finalizing: .zero
        }
    }

    public mutating func handle(_ event: LiveSessionEvent, at now: ContinuousClock.Instant) -> [LiveSessionEffect] {
        switch (state, event) {
        case (.idle, .start):
            state = .recording(since: now, recordedBefore: .zero, silence: .quiet(since: now))
            return [.beginCapture]
        case (.recording, .startFailed):
            state = .idle
            return []
        case (.idle, .recover):
            state = .finalizing(progress: 0)
            return [.finalize]

        case (.recording(let since, let recordedBefore, let silence), .pause):
            state = .paused(recorded: recordedBefore + (now - since))
            return Self.hidingWarning(silence) + [.pauseCapture]
        case (.paused(let recorded), .resume):
            state = .recording(since: now, recordedBefore: recorded, silence: .quiet(since: now))
            return [.resumeCapture]

        case (.recording(_, _, let silence), .stop):
            state = .stopping
            return Self.hidingWarning(silence) + [.finishCapture]
        case (.paused, .stop), (.recording, .resumeFailed):
            state = .stopping
            return [.finishCapture]

        case (.recording(let since, let recordedBefore, let silence), .tick(let levels)):
            return tick(levels, silence, since: since, recordedBefore: recordedBefore, at: now)
        case (.recording(let since, let recordedBefore, .warning), .keepRecording):
            state = .recording(since: since, recordedBefore: recordedBefore, silence: .quiet(since: now))
            return [.hideSilenceWarning]

        case (.stopping, .tracksFinished):
            state = .finalizing(progress: 0)
            return [.finalize]
        case (.finalizing(let progress), .finalizeProgress(let fraction)) where fraction > progress:
            state = .finalizing(progress: min(fraction, 1))
            return []
        case (.finalizing, .finalizeFinished), (.stopping, .failed), (.finalizing, .failed):
            state = .idle
            return []

        default:
            return []
        }
    }

    private mutating func tick(
        _ levels: TrackLevels,
        _ silence: Silence,
        since: ContinuousClock.Instant,
        recordedBefore: Duration,
        at now: ContinuousClock.Instant
    ) -> [LiveSessionEffect] {
        let silent = max(levels.microphone, levels.sourceApp) < silenceThreshold
        switch silence {
        case .quiet where !silent:
            state = .recording(since: since, recordedBefore: recordedBefore, silence: .quiet(since: now))
            return []
        case .warning where !silent:
            state = .recording(since: since, recordedBefore: recordedBefore, silence: .quiet(since: now))
            return [.hideSilenceWarning]
        case .quiet(let quietSince) where now - quietSince >= silenceTimeout:
            let until = now + silenceGrace
            state = .recording(since: since, recordedBefore: recordedBefore, silence: .warning(until: until))
            return [.showSilenceWarning(until: until)]
        case .warning(let until) where now >= until:
            state = .stopping
            return [.hideSilenceWarning, .finishCapture]
        case .quiet, .warning:
            return []
        }
    }

    private static func hidingWarning(_ silence: Silence) -> [LiveSessionEffect] {
        if case .warning = silence { [.hideSilenceWarning] } else { [] }
    }
}
