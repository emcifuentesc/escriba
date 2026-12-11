import Foundation
import Synchronization
import Testing
@testable import EscribaCore

extension Golden {
    /// Every fixture, private ones included, as a File Transcription: its words within the fixture's word error rate,
    /// and, where the fixture says, one Speaker per voice with every Utterance on the right one. A fixture over 30 s
    /// spans several chunks, so a word lost or repeated at a chunk boundary counts against its word error rate.
    @Suite struct FileTranscriptions {
        @Test(arguments: GoldenFixture.all)
        func transcribesWithinItsWordErrorRateAndTellsItsSpeakersApart(fixture: GoldenFixture) async throws {
            let transcriber = ChunkRecordingTranscriber(try await GoldenAudio.transcriber())
            let transcript = try await FileTranscription(transcriber: transcriber, diarizer: try await GoldenAudio.diarizer())
                .run(fixture.audio, language: fixture.language)
            let chunks = transcriber.chunkLengths

            let wer = WordErrorRate(reference: fixture.text, hypothesis: transcript.utterances.map(\.text).joined(separator: " "))
            print("\(fixture.testDescription): \(String(format: "%.1f", transcript.duration)) s in \(chunks.count) chunks, \(wer), \(transcript.speakers.count) Speakers")
            var voiceOfSpeaker: [Speaker.ID: Int] = [:]
            var misattributed = 0
            for utterance in transcript.utterances {
                let voice = fixture.voice(at: (utterance.start + utterance.end) / 2)
                if let voice {
                    let expected = voiceOfSpeaker[utterance.speaker] ?? voice
                    voiceOfSpeaker[utterance.speaker] = expected
                    if expected != voice { misattributed += 1 }
                }
                print(String(format: "[%6.2f-%6.2f] voice %@ → Speaker %d: ", utterance.start, utterance.end, voice.map(String.init) ?? "?", utterance.speaker) + utterance.text)
            }

            #expect(wer.rate <= fixture.maxWER, "\(wer)")
            if let speakers = fixture.expectations.speakers {
                #expect(transcript.speakers.count == speakers)
            }
            if let turns = fixture.expectations.turns {
                #expect(misattributed == 0)
                #expect(Set(voiceOfSpeaker.values).count == Set(turns.map(\.speaker)).count)
            }
            #expect(transcript.speakers.allSatisfy { $0.embedding?.isEmpty == false })
            #expect(chunks.allSatisfy { $0 <= 30 * 16_000 })
            let times = transcript.utterances.flatMap(\.words).map(\.start)
            #expect(!times.isEmpty && times == times.sorted())
        }
    }
}

private final class ChunkRecordingTranscriber: Transcriber {
    private let base: any Transcriber
    private let lengths = Mutex<[Int]>([])

    init(_ base: any Transcriber) { self.base = base }

    var chunkLengths: [Int] { lengths.withLock { $0 } }

    func transcribe(_ samples: [Float], language: Language) async throws -> Transcription {
        lengths.withLock { $0.append(samples.count) }
        return try await base.transcribe(samples, language: language)
    }
}
