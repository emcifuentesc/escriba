import Foundation

/// What the Dictation state machine reacts to: the hotkey, other keys, timers, and the transcriber's answer.
public enum DictationEvent: Equatable, Sendable {
    case hotkeyDown
    case hotkeyUp
    /// Any other key pressed while the hotkey is held means the user is typing a shortcut, not dictating.
    case otherKeyDown
    /// The wait for a second tap after a quick one ran out.
    case tapWindowElapsed
    case captureFailed
    case transcribed(String)
    case transcriptionFailed
}

public enum DictationState: Equatable, Sendable {
    case idle
    /// The hotkey is down; releasing it transcribes, unless it was only a tap.
    case holding(since: ContinuousClock.Instant)
    /// A quick tap ended; a second press soon after locks listening on.
    case tapped(at: ContinuousClock.Instant)
    /// Listening hands-free until the next tap.
    case locked
    case transcribing
}

/// What the menu bar shows of **Dictation**: whether it is listening or turning speech into text.
public enum DictationPhase: Equatable, Sendable {
    case idle
    case listening
    case transcribing
}

extension DictationState {
    public var phase: DictationPhase {
        switch self {
        case .idle: .idle
        case .holding, .tapped, .locked: .listening
        case .transcribing: .transcribing
        }
    }
}

public enum DictationIndicatorStyle: Equatable, Sendable {
    case holding
    case locked
}

/// The short sounds that tell the user, without looking, when listening starts and ends.
public enum DictationSound: Hashable, CaseIterable, Sendable {
    case start
    case stop
    case failed
}

/// Side effects the controller asks its host to perform, in order.
public enum DictationEffect: Equatable, Sendable {
    /// Comes before `startCapture` so the sound is under way, and after `stopCaptureAndTranscribe` so the
    /// microphone has already stopped.
    case play(DictationSound)
    case startCapture
    case showIndicator(DictationIndicatorStyle)
    case hideIndicator
    case cancelCapture
    /// Deliver `.tapWindowElapsed` after `DictationController.doubleTapGap`.
    case startTapWindow
    case stopCaptureAndTranscribe
    case insert(String)
}

/// Turns key events into **Dictation** effects. Hold the hotkey to listen and release to transcribe and insert;
/// double-tap it to listen hands-free until the next tap.
public struct DictationController: Sendable {
    /// A press shorter than this is a tap, not a hold.
    public static let longestTap = Duration.milliseconds(300)
    /// A second press this soon after a tap locks listening on.
    public static let doubleTapGap = Duration.milliseconds(400)

    public private(set) var state: DictationState = .idle

    public init() {}

    public mutating func handle(_ event: DictationEvent, at now: ContinuousClock.Instant) -> [DictationEffect] {
        switch (state, event) {
        case (.idle, .hotkeyDown):
            state = .holding(since: now)
            return [.showIndicator(.holding), .play(.start), .startCapture]

        case (.holding(let pressed), .hotkeyUp) where now - pressed < Self.longestTap:
            state = .tapped(at: now)
            return [.startTapWindow]
        case (.holding, .hotkeyUp), (.locked, .hotkeyDown):
            state = .transcribing
            return [.hideIndicator, .stopCaptureAndTranscribe, .play(.stop)]

        case (.tapped(let released), .hotkeyDown) where now - released <= Self.doubleTapGap:
            state = .locked
            return [.showIndicator(.locked)]
        case (.tapped, .hotkeyDown):
            state = .holding(since: now)
            return [.cancelCapture, .showIndicator(.holding), .play(.start), .startCapture]

        case (.holding, .otherKeyDown), (.tapped, .otherKeyDown), (.tapped, .tapWindowElapsed):
            state = .idle
            return [.hideIndicator, .cancelCapture]
        case (.holding, .captureFailed), (.tapped, .captureFailed), (.locked, .captureFailed):
            state = .idle
            return [.hideIndicator, .play(.failed)]

        case (.transcribing, .transcribed(let text)):
            state = .idle
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [.insert(trimmed)]
        case (.transcribing, .transcriptionFailed):
            state = .idle
            return [.play(.failed)]

        default:
            return []
        }
    }
}
