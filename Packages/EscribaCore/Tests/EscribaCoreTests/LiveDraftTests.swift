import Foundation
import Synchronization
import Testing
@testable import EscribaCore

/// Tone is speech and silence is not, by a fake detector with 0.1 s frames. The fake transcriber names how many samples
/// it got and returns nothing for a quiet tone, as the engine does for silence.
struct LiveDraftTests {
    static func tone(_ seconds: Double, amplitude: Float = 0.5) -> [Float] {
        (0..<Int(seconds * 16_000)).map { amplitude * sin(Float($0) * 2 * .pi * 440 / 16_000) }
    }

    static func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * 16_000))
    }

    /// Appends both tracks in odd-sized buffers, interleaved, as two audio threads would.
    static func play(microphone: [Float], sourceApp: [Float], into draft: LiveDraft) {
        for start in stride(from: 0, to: max(microphone.count, sourceApp.count), by: 333) {
            draft.microphone.append(Array(microphone[min(start, microphone.count)..<min(start + 333, microphone.count)]))
            draft.sourceApp.append(Array(sourceApp[min(start, sourceApp.count)..<min(start + 333, sourceApp.count)]))
        }
    }

    static func emptyDraft() -> Transcript {
        Transcript(title: "Draft", language: .spanish, speakers: [LiveDraft.me])
    }

    @Test func eachTrackIsCutAtPausesAndNoUtteranceSpansAPause() async throws {
        let detector = ToneDetector()
        let transcriber = NumberingTranscriber()
        let updates = Mutex<[LiveDraft.Update]>([])
        let draft = LiveDraft(Drafting(voiceActivity: detector, transcriber: { transcriber }), draft: Self.emptyDraft()) { update in
            updates.withLock { $0.append(update) }
        }

        Self.play(microphone: Self.tone(2), sourceApp: Self.silence(0.3) + Self.tone(1.5), into: draft)
        draft.pause()
        Self.play(
            microphone: Self.tone(1) + Self.silence(1),
            sourceApp: Self.tone(1) + Self.silence(1) + Self.tone(0.5, amplitude: 0.05) + Self.silence(1) + Self.tone(1),
            into: draft
        )
        let transcript = await draft.finish()

        let spans = transcript.utterances.map { [$0.speaker, Int($0.start * 16_000), Int($0.end * 16_000)] }
        #expect(spans == [
            [1, 0, 32_000],
            [2, 1_600, 28_800],
            [1, 32_000, 51_200],
            [2, 32_000, 51_200],
            [2, 84_800, 104_000],
        ] || spans == [
            [1, 0, 32_000],
            [2, 1_600, 28_800],
            [2, 32_000, 51_200],
            [1, 32_000, 51_200],
            [2, 84_800, 104_000],
        ])
        #expect(transcript.speakers == [LiveDraft.me, LiveDraft.sourceAppSpeaker])
        #expect(transcript.utterances.map(\.text).allSatisfy { $0.hasPrefix("heard") })
        #expect(transcript.utterances[0].words == [TimedWord(text: "heard", start: 0.1, end: 0.2)])
        #expect(transcript.utterances[2].words == [TimedWord(text: "heard", start: 2.1, end: 2.2)])
        #expect(transcriber.calls.withLock(\.self).languages == [.spanish])
        #expect(transcriber.calls.withLock(\.self).mostAtOnce == 1)
        #expect(detector.listeners.load(ordering: .relaxed) == 4)

        let delivered = updates.withLock(\.self)
        #expect(delivered.map(\.draft.utterances.count) == [1, 2, 3, 4, 5])
        #expect(delivered.last?.draft == transcript)
        let pauseEnded = delivered.filter { $0.utterance.end <= 2 }
        #expect(pauseEnded.count == 2 && pauseEnded.allSatisfy { $0.latency == nil })
        let stopEnded = delivered.filter { $0.utterance.start >= 5 }
        #expect(stopEnded.count == 1 && stopEnded.allSatisfy { $0.latency == nil })
        let heardEnding = delivered.filter { $0.utterance.start == 2 }
        #expect(heardEnding.count == 2 && heardEnding.allSatisfy { $0.latency != nil })

        var corrected = transcript
        #expect(throws: CorrectionError.draft) { try corrected.rename(speaker: 1, label: "Ana") }
    }

    @Test func withoutATranscriberTheSessionGoesWithoutADraft() async {
        let draft = LiveDraft(Drafting(voiceActivity: ToneDetector(), transcriber: { nil }), draft: Self.emptyDraft()) { _ in
            Issue.record("nothing is delivered")
        }
        Self.play(microphone: Self.tone(2) + Self.silence(1), sourceApp: Self.tone(2) + Self.silence(1), into: draft)
        let transcript = await draft.finish()
        #expect(transcript.utterances.isEmpty)
        #expect(transcript.speakers == [LiveDraft.me])
    }
}

final class ToneDetector: VoiceActivityDetector {
    let frameLength = 1_600
    let listeners = Atomic<Int>(0)

    func listener() async throws -> any VoiceActivityListener {
        listeners.add(1, ordering: .relaxed)
        return LoudnessListener()
    }

    struct LoudnessListener: VoiceActivityListener {
        func speechProbability(_ frame: [Float]) async throws -> Float {
            let rms = (frame.reduce(0) { $0 + $1 * $1 } / Float(frame.count)).squareRoot()
            return rms > 0.01 ? 0.9 : 0.1
        }
    }
}

final class NumberingTranscriber: Transcriber {
    struct Calls {
        var languages: Set<Language> = []
        var inFlight = 0
        var mostAtOnce = 0
    }

    let calls = Mutex(Calls())

    func transcribe(_ samples: [Float], language: Language) async throws -> Transcription {
        calls.withLock {
            $0.languages.insert(language)
            $0.inFlight += 1
            $0.mostAtOnce = max($0.mostAtOnce, $0.inFlight)
        }
        try await Task.sleep(for: .milliseconds(5))
        calls.withLock { $0.inFlight -= 1 }
        guard (samples.map(abs).max() ?? 0) > 0.1 else { return Transcription(text: " ", words: []) }
        return Transcription(text: "heard \(samples.count)", words: [TimedWord(text: "heard", start: 0.1, end: 0.2)])
    }
}
