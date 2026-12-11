import Foundation
import Testing
@testable import EscribaCore

extension Golden {
    @Suite struct Throughput {
        /// The target on an M3 Pro for an hour of audio Finalized with diarization.
        static let perHourTarget = Duration.seconds(90)

        /// Finalizes the English conversation repeated to about five minutes and scales the time to an hour. Diarization
        /// may split one voice into two Speakers over that length (Merge Speakers fixes that), but no Speaker may mix voices.
        @Test func anHourIsFinalizedWithDiarizationWithin90s() async throws {
            let fixture = try GoldenAudio.fixture("conversation-en")
            let conversation = try await AudioDecoder.decode(fixture.audio).samples
            let duration = Double(conversation.count) / AudioTrack.sampleRate
            let repeats = Int((300 / duration).rounded(.up))
            let track = AudioTrack(samples: Array([[Float]](repeating: conversation, count: repeats).joined()))
            let minutes = Double(track.samples.count) / AudioTrack.sampleRate / 60
            let finalizer = Finalizer(transcriber: try await GoldenAudio.transcriber(), diarizer: try await GoldenAudio.diarizer())

            var transcript: Transcript?
            let elapsed = try await ContinuousClock().measure {
                transcript = try await finalizer.finalize(tracks: [track], language: fixture.language, prior: Transcript(title: "", language: fixture.language))
            }
            let perHour = elapsed * (60 / minutes)

            print(String(format: "Audio: %.1f min on %@", minutes, Self.chip))
            print("Finalize with diarization: \(elapsed) → \(perHour) per hour, \(transcript?.utterances.flatMap(\.words).count ?? 0) words")
            for speaker in transcript?.speakers ?? [] {
                let utterances = transcript?.utterances.filter { $0.speaker == speaker.id } ?? []
                let voices = Set(utterances.compactMap { fixture.voice(at: (($0.start + $0.end) / 2).truncatingRemainder(dividingBy: duration)) })
                print("Speaker \(speaker.id): \(utterances.count) utterances, voices \(voices.sorted())")
                #expect(voices.count == 1, "Speaker \(speaker.id) mixes voices")
            }
            #expect(perHour <= Self.perHourTarget)
        }

        static var chip: String {
            var size = 0
            sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
            var name = [CChar](repeating: 0, count: size)
            sysctlbyname("machdep.cpu.brand_string", &name, &size, nil, 0)
            return String(decoding: name.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)
        }
    }
}
