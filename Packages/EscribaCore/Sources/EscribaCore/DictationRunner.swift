import Foundation
import Observation
import os

/// The floating panel shown while **Dictation** is listening.
@MainActor
public protocol DictationIndicator {
    func show(_ style: DictationIndicatorStyle)
    func hide()
}

/// Plays the **Dictation** sounds; the user can turn them off in Settings.
@MainActor
public protocol DictationSounds {
    func play(_ sound: DictationSound)
}

/// Feeds events to a `DictationController` and carries out the effects it asks for.
@MainActor @Observable
public final class DictationRunner {
    /// Holds shorter than this are treated as an accidental tap and not transcribed.
    static let minimumSamples = 4_000

    /// Not observed: every keystroke on the Mac reaches it, and nothing should redraw for those.
    @ObservationIgnored public private(set) var controller = DictationController()
    /// Changes only when Dictation starts listening, starts transcribing, or ends, so the menu bar redraws only then.
    public private(set) var phase = DictationPhase.idle
    /// From releasing the hotkey to handing text to the inserter, for the most recent Dictation.
    public private(set) var lastLatency: Duration?
    public private(set) var history = DictationHistory()

    @ObservationIgnored private let capture: any AudioCapture
    @ObservationIgnored private let inserter: any TextInserter
    @ObservationIgnored private let indicator: any DictationIndicator
    @ObservationIgnored private let sounds: (any DictationSounds)?
    @ObservationIgnored private let transcriber: @MainActor () -> (any Transcriber)?
    @ObservationIgnored private let activeLanguage: @MainActor () -> Language
    @ObservationIgnored private let vocabulary: @MainActor () -> DictationVocabulary
    /// The language the in-flight Dictation was transcribed in, so its Spoken Commands match what was said.
    @ObservationIgnored private var dictatedLanguage = Language.auto
    @ObservationIgnored private let now: @MainActor () -> ContinuousClock.Instant
    @ObservationIgnored private let activity: InteractiveActivity?
    @ObservationIgnored private var releasedAt: ContinuousClock.Instant?
    @ObservationIgnored private var tapWindow: Task<Void, Never>?
    @ObservationIgnored private var transcription: Task<Void, Never>?
    @ObservationIgnored private var keepingWarm: Task<Void, Never>?

    private static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "dictation")

    public init(
        capture: any AudioCapture,
        inserter: any TextInserter,
        indicator: any DictationIndicator,
        sounds: (any DictationSounds)? = nil,
        transcriber: @escaping @MainActor () -> (any Transcriber)?,
        activeLanguage: @escaping @MainActor () -> Language,
        vocabulary: @escaping @MainActor () -> DictationVocabulary = { DictationVocabulary() },
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        activity: InteractiveActivity? = nil
    ) {
        self.capture = capture
        self.inserter = inserter
        self.indicator = indicator
        self.sounds = sounds
        self.transcriber = transcriber
        self.activeLanguage = activeLanguage
        self.vocabulary = vocabulary
        self.now = now
        self.activity = activity
    }

    public func handle(_ event: DictationEvent) {
        // Without a loaded model there is nothing to dictate with, so a new press is ignored.
        if event == .hotkeyDown, controller.state == .idle, transcriber() == nil { return }
        let effects = controller.handle(event, at: now())
        if case .tapped = controller.state {} else {
            tapWindow?.cancel()
        }
        for effect in effects {
            perform(effect)
        }
        if controller.state.phase != phase { phase = controller.state.phase }
        // From the first press until the text is inserted or dropped, the Queue stays off the speech model.
        if controller.state == .idle { activity?.release(.dictation) } else { activity?.claim(.dictation) }
    }

    /// Resolves once the in-flight transcription, if any, has been handled.
    public func waitForTranscription() async {
        await transcription?.value
    }

    /// Resolves once the wait for a second tap, if any, has ended.
    func waitForTapWindow() async {
        await tapWindow?.value
    }

    private func perform(_ effect: DictationEffect) {
        switch effect {
        case .play(let sound):
            sounds?.play(sound)
        case .startCapture:
            do {
                try capture.start()
                if let transcriber = transcriber() {
                    keepingWarm = Task { await transcriber.startKeepingWarm() }
                }
            } catch {
                Self.log.error("Microphone didn't start: \(error.localizedDescription, privacy: .public)")
                handle(.captureFailed)
            }
        case .showIndicator(let style):
            indicator.show(style)
        case .hideIndicator:
            indicator.hide()
        case .cancelCapture:
            _ = capture.stop()
            stopKeepingWarm()
        case .startTapWindow:
            tapWindow = Task {
                try? await Task.sleep(for: DictationController.doubleTapGap)
                guard !Task.isCancelled else { return }
                handle(.tapWindowElapsed)
            }
        case .stopCaptureAndTranscribe:
            releasedAt = .now
            dictatedLanguage = activeLanguage()
            transcribe(capture.stop(), language: dictatedLanguage)
        case .insert(let transcript):
            let text = vocabulary().apply(to: transcript, language: dictatedLanguage)
            guard !text.isEmpty else { return }
            inserter.insert(text)
            history.record(text)
            if let releasedAt {
                lastLatency = .now - releasedAt
                Self.log.info("Dictation inserted \(text.count) characters \(self.lastLatency!, privacy: .public) after release")
            }
        }
    }

    private func transcribe(_ samples: [Float], language: Language) {
        guard samples.count >= Self.minimumSamples, let transcriber = transcriber() else {
            stopKeepingWarm()
            handle(.transcribed(""))
            return
        }
        transcription = Task {
            await stopKeepingWarm(transcriber)
            do {
                let result = try await transcriber.transcribe(samples, language: language)
                handle(.transcribed(result.text))
            } catch {
                Self.log.error("Dictation transcription failed: \(error.localizedDescription, privacy: .public)")
                handle(.transcriptionFailed)
            }
        }
    }

    private func stopKeepingWarm() {
        guard let transcriber = transcriber() else { return }
        Task { await stopKeepingWarm(transcriber) }
    }

    /// Waits for the start to land first, so a quick release can't leave the warm-up loop running.
    private func stopKeepingWarm(_ transcriber: any Transcriber) async {
        await keepingWarm?.value
        await transcriber.stopKeepingWarm()
    }
}
