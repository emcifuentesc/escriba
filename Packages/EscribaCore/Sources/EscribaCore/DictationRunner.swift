import Foundation
import os

/// The floating panel shown while **Dictation** is listening.
@MainActor
public protocol DictationIndicator {
    func show()
    func hide()
}

/// Feeds events to a `DictationController` and carries out the effects it asks for.
@MainActor
public final class DictationRunner {
    /// Holds shorter than this are treated as an accidental tap and not transcribed.
    static let minimumSamples = 4_000

    public private(set) var controller: DictationController
    /// From releasing the hotkey to handing text to the inserter, for the most recent Dictation.
    public private(set) var lastLatency: Duration?

    private let capture: any AudioCapture
    private let inserter: any TextInserter
    private let indicator: any DictationIndicator
    private let transcriber: @MainActor () -> (any Transcriber)?
    private var releasedAt: ContinuousClock.Instant?
    private var transcription: Task<Void, Never>?
    private var keepingWarm: Task<Void, Never>?

    private static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "dictation")

    public init(
        controller: DictationController = DictationController(),
        capture: any AudioCapture,
        inserter: any TextInserter,
        indicator: any DictationIndicator,
        transcriber: @escaping @MainActor () -> (any Transcriber)?
    ) {
        self.controller = controller
        self.capture = capture
        self.inserter = inserter
        self.indicator = indicator
        self.transcriber = transcriber
    }

    public func handle(_ event: DictationEvent) {
        // Without a loaded model there is nothing to dictate with, so the press is ignored.
        if event == .hotkeyDown, transcriber() == nil { return }
        for effect in controller.handle(event) {
            perform(effect)
        }
    }

    /// Resolves once the in-flight transcription, if any, has been handled.
    public func waitForTranscription() async {
        await transcription?.value
    }

    private func perform(_ effect: DictationEffect) {
        switch effect {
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
        case .showIndicator:
            indicator.show()
        case .hideIndicator:
            indicator.hide()
        case .cancelCapture:
            _ = capture.stop()
            stopKeepingWarm()
        case .stopCaptureAndTranscribe(let language):
            releasedAt = .now
            transcribe(capture.stop(), language: language)
        case .insert(let text):
            inserter.insert(text)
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
