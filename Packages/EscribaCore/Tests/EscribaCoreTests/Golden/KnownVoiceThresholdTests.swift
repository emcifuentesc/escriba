import Foundation
import Testing
@testable import EscribaCore

/// Where `KnownVoice.threshold` comes from: the real diarizer over the golden fixtures, whose system voices recur across
/// recordings (Daniel and Samantha in two each). Every pair of voices from different recordings must fall on
/// the right side of the threshold: the same voice within it, different voices beyond it. Needs only the diarization
/// models, so it runs wherever the app has downloaded them, and is skipped otherwise, as in CI:
/// `swift test --filter KnownVoiceThreshold`
@Suite(.enabled(if: FileManager.default.fileExists(atPath: FluidAudioDiarizer.defaultModelsDirectory.path), "needs the diarization models"))
struct KnownVoiceThresholdTests {
    /// Each recording's voices in order of first appearance, as `GoldenAudio/generate.swift` scripts them. The Echo
    /// fixture's Source App track is left out: the diarizer hears its two voices as one, so its embedding is a blend.
    static let recordings: [(file: String, voices: [String])] = [
        ("conversation-en.m4a", ["Samantha", "Daniel"]),
        ("conversation-es.m4a", ["Paulina", "Reed"]),
        ("short-turn-en.m4a", ["Karen", "Daniel"]),
        ("dictation-en.m4a", ["Samantha"]),
    ]

    struct Voice {
        let recording: String
        let name: String
        let embedding: [Float]
    }

    @Test func theSameVoiceInAnotherRecordingIsWithinTheThresholdAndOtherVoicesAreBeyondIt() async throws {
        let diarizer = FluidAudioDiarizer()
        var voices: [Voice] = []
        for (file, names) in Self.recordings {
            let track = try await AudioDecoder.decode(GoldenAudio.directory.appending(path: file))
            let diarization = try await diarizer.diarize(track.samples, speakerCount: nil) { _ in }
            var keys: [String] = []
            for turn in diarization.turns.sorted(by: { $0.start < $1.start }) where !keys.contains(turn.speakerKey) {
                keys.append(turn.speakerKey)
            }
            #expect(keys.count == names.count, "\(file): diarized \(keys.count) voices")
            for (key, name) in zip(keys, names) {
                voices.append(Voice(recording: file, name: name, embedding: try #require(diarization.embeddings[key])))
            }
        }

        var same: [Float] = []
        var different: [Float] = []
        for (i, a) in voices.enumerated() {
            for b in voices[(i + 1)...] where a.recording != b.recording {
                let distance = cosineDistance(a.embedding, b.embedding)
                print(String(format: "%.3f  %@ (%@) – %@ (%@)", distance, a.name, a.recording, b.name, b.recording))
                if a.name == b.name { same.append(distance) } else { different.append(distance) }
            }
        }
        let closestSame = try #require(same.max())
        let closestDifferent = try #require(different.min())
        print(String(format: "same voice: %.3f–%.3f over %d pairs; different voices: %.3f–%.3f over %d pairs",
                     same.min()!, closestSame, same.count, closestDifferent, different.max()!, different.count))

        #expect(closestSame <= KnownVoice.threshold)
        #expect(closestDifferent > KnownVoice.threshold)

        let ids = Dictionary(uniqueKeysWithValues: Self.recordings.map { ($0.file, UUID()) })
        func transcript(of file: String, labeled: Bool) throws -> Transcript {
            let heard = voices.filter { $0.recording == file }
            var transcript = Transcript(
                id: ids[file]!,
                title: file,
                language: .auto,
                stage: .finalized,
                speakers: heard.indices.map { Speaker(id: $0 + 1, embedding: heard[$0].embedding) }
            )
            if labeled {
                for index in heard.indices { try transcript.rename(speaker: index + 1, label: heard[index].name) }
            }
            return transcript
        }
        let library = try Self.recordings.map { try transcript(of: $0.file, labeled: true) }
        for (file, names) in Self.recordings {
            let elsewhere = Set(Self.recordings.filter { $0.file != file }.flatMap(\.voices))

            let suggested = try transcript(of: file, labeled: false).suggestingLabels(from: KnownVoice.all(in: library))

            #expect(suggested.speakers.map(\.label) == names.map { elsewhere.contains($0) ? $0 : nil }, "\(file)")
        }
    }
}
