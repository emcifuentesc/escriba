import Foundation

/// What the Dictation state machine reacts to: the hotkey, other keys, and the transcriber's answer.
public enum DictationEvent: Equatable, Sendable {
    case hotkeyDown
    case hotkeyUp
    /// Any other key pressed while the hotkey is held means the user is typing a shortcut, not dictating.
    case otherKeyDown
    case captureFailed
    case transcribed(String)
    case transcriptionFailed
}

public enum DictationState: Equatable, Sendable {
    case idle
    case listening
    case transcribing
}

/// Side effects the controller asks its host to perform, in order.
public enum DictationEffect: Equatable, Sendable {
    case startCapture
    case showIndicator
    case hideIndicator
    case cancelCapture
    case stopCaptureAndTranscribe(Language)
    case insert(String)
}

/// Turns key events into **Dictation** effects: hold the hotkey to listen, release to transcribe and insert.
public struct DictationController: Sendable {
    public private(set) var state: DictationState = .idle
    /// English until the **Active Language** and **Language Set** exist (#15).
    public var activeLanguage: Language

    public init(activeLanguage: Language = .english) {
        self.activeLanguage = activeLanguage
    }

    public mutating func handle(_ event: DictationEvent) -> [DictationEffect] {
        switch (state, event) {
        case (.idle, .hotkeyDown):
            state = .listening
            return [.showIndicator, .startCapture]
        case (.listening, .hotkeyUp):
            state = .transcribing
            return [.hideIndicator, .stopCaptureAndTranscribe(activeLanguage)]
        case (.listening, .otherKeyDown):
            state = .idle
            return [.hideIndicator, .cancelCapture]
        case (.listening, .captureFailed):
            state = .idle
            return [.hideIndicator]
        case (.transcribing, .transcribed(let text)):
            state = .idle
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [.insert(trimmed)]
        case (.transcribing, .transcriptionFailed):
            state = .idle
            return []
        default:
            return []
        }
    }
}
