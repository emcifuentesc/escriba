import Foundation
import Testing
@testable import EscribaCore

extension Golden {
    /// The speakers-and-mic case: the microphone hears Me and, quieter and a little late, the Source App coming back out
    /// of the speakers. That Echo must never be attributed to Me.
    @Suite struct Echo {
        static let directory = GoldenAudio.directory.appending(path: "echo", directoryHint: .isDirectory)
        static let maxWER = 0.15

        @Test func theSourceAppIsItsSpeakersAndMeIsOnlyMe() async throws {
            let sourceApp = AudioTrack(samples: try await AudioDecoder.decode(Self.directory.appending(path: "source-app.m4a")).samples)
            let microphone = AudioTrack(samples: try await AudioDecoder.decode(Self.directory.appending(path: "microphone.m4a")).samples, role: .me)
            let transcript = try await Finalizer(transcriber: try await GoldenAudio.transcriber(), diarizer: try await GoldenAudio.diarizer())
                .finalize(tracks: [sourceApp, microphone], language: .english, prior: Transcript(title: "", language: .english))

            for utterance in transcript.utterances {
                print(String(format: "[%6.2f-%6.2f] %@: %@", utterance.start, utterance.end, transcript.speaker(utterance.speaker)?.name ?? "?", utterance.text))
            }
            let me = try #require(transcript.speakers.first { $0.role == .me })
            func text(_ isMe: Bool) -> String {
                transcript.utterances.filter { ($0.speaker == me.id) == isMe }.map(\.text).joined(separator: " ")
            }
            let sourceAppWER = WordErrorRate(reference: try String(contentsOf: Self.directory.appending(path: "source-app.txt"), encoding: .utf8), hypothesis: text(false))
            let meWER = WordErrorRate(reference: try String(contentsOf: Self.directory.appending(path: "me.txt"), encoding: .utf8), hypothesis: text(true))
            print("Source App: \(sourceAppWER)")
            print("Me: \(meWER)")

            #expect(sourceAppWER.rate <= Self.maxWER, "\(sourceAppWER)")
            withKnownIssue("Echo is attributed to Me until the Echo filter (#18)") {
                #expect(meWER.rate <= Self.maxWER, "\(meWER)")
            }
        }
    }
}
