import Foundation
import Testing
@testable import EscribaCore

extension Golden {
    /// The speakers-and-mic case: the microphone hears Me and, quieter and a little late, the Source App coming back out
    /// of the speakers. At the end Me talks over the Source App. That Echo must never be attributed to Me, and Me's own
    /// speech, overlapping or not, must stay.
    @Suite struct Echo {
        static let directory = GoldenAudio.directory.appending(path: "echo", directoryHint: .isDirectory)
        static let maxWER = 0.15
        static let maxDraftWER = 0.25

        static func tracks() async throws -> (sourceApp: AudioTrack, microphone: AudioTrack) {
            (
                AudioTrack(samples: try await AudioDecoder.decode(directory.appending(path: "source-app.m4a")).samples),
                AudioTrack(samples: try await AudioDecoder.decode(directory.appending(path: "microphone.m4a")).samples, role: .me)
            )
        }

        static func reference(_ name: String) throws -> String {
            try String(contentsOf: directory.appending(path: name), encoding: .utf8)
        }

        static func print(_ transcript: Transcript) {
            for utterance in transcript.utterances {
                Swift.print(String(format: "[%6.2f-%6.2f] %@: %@", utterance.start, utterance.end, transcript.speaker(utterance.speaker)?.name ?? "?", utterance.text))
            }
        }

        @Test func theSourceAppIsItsSpeakersAndMeIsOnlyMe() async throws {
            let (sourceApp, microphone) = try await Self.tracks()
            let finalizer = Finalizer(transcriber: try await GoldenAudio.transcriber(), diarizer: try await GoldenAudio.diarizer())
            let transcript = try await finalizer.finalize(tracks: [sourceApp, microphone], language: .english, prior: Transcript(title: "", language: .english))
            let unfiltered = try await finalizer.finalize(tracks: [microphone], language: .english, prior: Transcript(title: "", language: .english))

            Self.print(transcript)
            let me = try #require(transcript.speakers.first { $0.role == .me })
            func text(_ isMe: Bool) -> String {
                transcript.utterances.filter { ($0.speaker == me.id) == isMe }.map(\.text).joined(separator: " ")
            }
            let sourceAppWER = WordErrorRate(reference: try Self.reference("source-app.txt"), hypothesis: text(false))
            let meWER = WordErrorRate(reference: try Self.reference("me.txt"), hypothesis: text(true))
            let unfilteredWER = WordErrorRate(reference: try Self.reference("me.txt"), hypothesis: unfiltered.utterances.map(\.text).joined(separator: " "))
            Swift.print("Source App: \(sourceAppWER)")
            Swift.print("Me: \(meWER)")
            Swift.print("Me without the Echo filter: \(unfilteredWER)")

            #expect(sourceAppWER.rate <= Self.maxWER, "\(sourceAppWER)")
            #expect(meWER.rate <= Self.maxWER, "\(meWER)")
            #expect(WordErrorRate.words(text(true)).contains("tonight"), "Me talking over the Source App is kept")
        }

        /// From the Live Session on Dia over the Mac's speakers: the Source App tap's first samples arrived 1.44 s after
        /// the microphone's, and every Echo stayed on Me because it fell 1.5 s after the Source App's same words. Here
        /// the microphone starts at once and the tap 1.5 s later, both delivering 100 ms buffers in real time.
        @Test func aSourceAppThatStartsLateIsStillEcho() async throws {
            let (sourceApp, microphone) = try await Self.tracks()
            let lateness = 1.5
            let start = ContinuousClock.now
            func recorded(_ samples: [Float], startingAfter seconds: Double) -> [Float] {
                let timeline = TrackTimeline(startingAt: start)
                let buffer = Int(AudioTrack.sampleRate / 10)
                return stride(from: 0, to: samples.count, by: buffer).flatMap { offset in
                    let end = min(offset + buffer, samples.count)
                    return timeline.place(Array(samples[offset..<end]), arrivedAt: start + .seconds(seconds + Double(end) / AudioTrack.sampleRate))
                }
            }
            let silence = [Float](repeating: 0, count: Int(lateness * AudioTrack.sampleRate))
            let tracks = [
                AudioTrack(samples: recorded(sourceApp.samples, startingAfter: lateness)),
                AudioTrack(samples: recorded(silence + microphone.samples, startingAfter: 0), role: .me),
            ]

            let finalizer = Finalizer(transcriber: try await GoldenAudio.transcriber(), diarizer: try await GoldenAudio.diarizer())
            let transcript = try await finalizer.finalize(tracks: tracks, language: .english, prior: Transcript(title: "", language: .english))

            Self.print(transcript)
            let me = try #require(transcript.speakers.first { $0.role == .me })
            let meText = transcript.utterances.filter { $0.speaker == me.id }.map(\.text).joined(separator: " ")
            let meWER = WordErrorRate(reference: try Self.reference("me.txt"), hypothesis: meText)
            Swift.print("Me, with the Source App 1.5 s late: \(meWER)")
            #expect(meWER.rate <= Self.maxWER, "\(meWER)")
        }

        /// The same tracks through the Draft Transcript, with real Silero VAD and the real transcriber, as fast as they go.
        @Test func theDraftKeepsEchoOffMeToo() async throws {
            let (sourceApp, microphone) = try await Self.tracks()
            let transcriber = try await GoldenAudio.transcriber()
            let voiceActivity = SileroVoiceActivity(modelsDirectory: URL.temporaryDirectory.appending(path: "escriba-vad-models"))
            let live = LiveDraft(
                Drafting(voiceActivity: voiceActivity, transcriber: { transcriber }),
                draft: Transcript(title: "Echo", language: .english, speakers: [LiveDraft.me])
            ) { _ in }
            for start in stride(from: 0, to: max(sourceApp.samples.count, microphone.samples.count), by: 320) {
                live.microphone.append(Array(microphone.samples[min(start, microphone.samples.count)..<min(start + 320, microphone.samples.count)]))
                live.sourceApp.append(Array(sourceApp.samples[min(start, sourceApp.samples.count)..<min(start + 320, sourceApp.samples.count)]))
            }
            let draft = await live.finish()

            Self.print(draft)
            let meText = draft.utterances.filter { $0.speaker == LiveDraft.me.id }.map(\.text).joined(separator: " ")
            let meWER = WordErrorRate(reference: try Self.reference("me.txt"), hypothesis: meText)
            Swift.print("Draft Me: \(meWER)")
            #expect(meWER.rate <= Self.maxDraftWER, "\(meWER)")
            #expect(WordErrorRate.words(meText).contains("tonight"), "Me talking over the Source App is kept")
        }
    }
}
