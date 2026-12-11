import Foundation
import Synchronization
import Testing
@testable import EscribaCore

extension Golden {
    /// From #17: a Draft Utterance arrives within 1 s of the speaker pausing. Feeds the dictation fixture three times,
    /// each followed by 2.5 s of silence, into the draft at real-time pace with real Silero VAD and the real
    /// transcriber. The end of speech in each copy is the last 10 ms window above -40 dBFS of the clip scaled so its
    /// loudest 10 ms is at -20 dBFS, a usual speaking level.
    @Suite struct DraftLatency {
        static let target = Duration.seconds(1)
        static let copies = 3
        static let gap = 2.5
        static let bufferLength = 320
        static let window = 160

        @Test func eachUtteranceArrivesWithinASecondOfThePause() async throws {
            let fixture = try GoldenAudio.fixture("dictation-en")
            let transcriber = try await GoldenAudio.transcriber()
            let voiceActivity = SileroVoiceActivity(modelsDirectory: URL.temporaryDirectory.appending(path: "escriba-vad-models"))
            _ = try await voiceActivity.listener()

            let samples = Self.normalized(try await AudioDecoder.decode(fixture.audio).samples)
            let copy = samples + [Float](repeating: 0, count: Int(Self.gap * AudioTrack.sampleRate))
            let input = Array((0..<Self.copies).map { _ in copy }.joined())
            let speechEnds = (0..<Self.copies).map { $0 * copy.count + Self.speechEnd(of: samples) }

            let delivered = Mutex<[(utterance: Utterance, at: ContinuousClock.Instant, latency: Duration?)]>([])
            let draft = LiveDraft(
                Drafting(voiceActivity: voiceActivity, transcriber: { transcriber }),
                draft: Transcript(title: "Draft latency", language: fixture.language, speakers: [LiveDraft.me])
            ) { update in
                delivered.withLock { $0.append((update.utterance, .now, update.latency)) }
            }

            var fedAt: [Int: ContinuousClock.Instant] = [:]
            let started = ContinuousClock.now
            for (index, start) in stride(from: 0, to: input.count, by: Self.bufferLength).enumerated() {
                try await Task.sleep(until: started + .milliseconds(20) * index, clock: .continuous)
                let end = min(start + Self.bufferLength, input.count)
                draft.microphone.append(Array(input[start..<end]))
                for speechEnd in speechEnds where (start..<end).contains(speechEnd - 1) {
                    fedAt[speechEnd] = .now
                }
            }
            _ = await draft.finish()

            let utterances = delivered.withLock(\.self)
            for (utterance, at, latency) in utterances {
                print(String(
                    format: "[%6.2f-%6.2f] arrived %5.0f ms after its speech ended (as cut), %5.0f ms after the feed started: %@",
                    utterance.start, utterance.end, (latency?.timeInterval ?? .nan) * 1000, (at - started).timeInterval * 1000, utterance.text
                ))
            }
            var latencies: [Duration] = []
            for speechEnd in speechEnds {
                let seconds = Double(speechEnd) / AudioTrack.sampleRate
                // The last loud window can be a breath after the last word, so the VAD's end may come earlier.
                let arrival = try #require(utterances.min { abs($0.utterance.end - seconds) < abs($1.utterance.end - seconds) })
                latencies.append(arrival.at - (try #require(fedAt[speechEnd])))
                print(String(format: "Speech ended at %6.2f s; its Utterance [%6.2f-%6.2f] arrived %4.0f ms later",
                             seconds, arrival.utterance.start, arrival.utterance.end, latencies.last!.timeInterval * 1000))
            }
            let firstCopy = utterances.filter { $0.utterance.end <= Double(copy.count) / AudioTrack.sampleRate }
            let wer = WordErrorRate(reference: fixture.text, hypothesis: firstCopy.map(\.utterance.text).joined(separator: " "))
            print("First copy: \(wer)")
            #expect(latencies.allSatisfy { $0 <= Self.target })
            #expect(utterances.compactMap(\.latency).allSatisfy { $0 <= Self.target })
            #expect(wer.rate <= fixture.maxWER, "\(wer)")
        }

        /// The RMS of each 10 ms window.
        static func loudness(_ samples: [Float]) -> [Float] {
            stride(from: 0, to: samples.count - window + 1, by: window).map { start in
                (samples[start..<start + window].reduce(0) { $0 + $1 * $1 } / Float(window)).squareRoot()
            }
        }

        static func normalized(_ samples: [Float]) -> [Float] {
            let gain = 0.1 / (loudness(samples).max() ?? 1)
            return samples.map { $0 * gain }
        }

        /// One past the last 10 ms window above -40 dBFS.
        static func speechEnd(of samples: [Float]) -> Int {
            (loudness(samples).lastIndex { $0 > 0.01 }.map { $0 + 1 } ?? 0) * window
        }
    }
}
