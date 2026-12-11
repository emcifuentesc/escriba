import Foundation
import Testing
@testable import EscribaCore

@Suite struct FluidAudioDiarizerPinTests {
    /// Bumping FluidAudio may move its diarization models to another revision. Check the new models, then update this.
    @Test func modelsComeFromThePinnedRevision() {
        #expect(FluidAudioDiarizer.modelRevision == "df2625ac79a7ac6b65ad868fee6d80f320da4232")
    }
}

/// Runs only with a real bundle and clips of different voices in one language, one per voice, which CI doesn't have.
/// The first run downloads the diarization models (about 22 MB) into a temporary folder.
/// `ESCRIBA_MODEL_FOLDER=/path/to/bundle ESCRIBA_SPEAKER_CLIPS=/a.wav:/b.wav swift test --filter FluidAudioDiarizerEngine`
/// Cuts each clip in two at a pause and takes turns, A B A B, a short breath apart, so every change of Speaker has to
/// come from diarization rather than a pause.
@Suite(.enabled(if: speakerEnvironment() != nil, "needs ESCRIBA_MODEL_FOLDER and ESCRIBA_SPEAKER_CLIPS"), .serialized)
struct FluidAudioDiarizerEngineTests {
    static let modelsDirectory = URL.temporaryDirectory.appending(path: "escriba-diarization-models", directoryHint: .isDirectory)

    @Test func aConversationGivesOneSpeakerPerVoiceEachUtteranceToTheRightOne() async throws {
        let (folder, clips) = try #require(speakerEnvironment())
        let conversation = try await Conversation(clips: clips)
        let transcriber = try await CohereMetalTranscriber(bundle: ModelBundle(folder: folder, origin: .customFolder))
        let diarizer = FluidAudioDiarizer(modelsDirectory: Self.modelsDirectory)
        try await diarizer.prepare()

        let transcript = try await Finalizer(transcriber: transcriber, diarizer: diarizer)
            .finalize(tracks: [conversation.track], language: .auto, prior: Transcript(title: "", language: .auto))

        var voiceOfSpeaker: [Speaker.ID: Int] = [:]
        var misattributed = 0
        for utterance in transcript.utterances {
            let voice = conversation.voice(at: (utterance.start + utterance.end) / 2)
            let expected = voiceOfSpeaker[utterance.speaker] ?? voice
            voiceOfSpeaker[utterance.speaker] = expected
            if expected != voice { misattributed += 1 }
            print(String(format: "[%6.2f-%6.2f] voice %d → Speaker %d: ", utterance.start, utterance.end, voice, utterance.speaker) + utterance.text)
        }
        print("Speakers: \(transcript.speakers.map { "\($0.id) (\($0.embedding?.count ?? 0)-d embedding)" })")

        #expect(transcript.speakers.count == clips.count)
        #expect(Set(voiceOfSpeaker.values).count == clips.count)
        #expect(misattributed == 0)
        #expect(transcript.speakers.allSatisfy { $0.embedding?.isEmpty == false })
    }

    /// Prints how long diarization and the whole Finalize take on the conversation repeated to about five minutes,
    /// and both scaled to an hour. Diarization may split one voice into two Speakers here (Merge Speakers fixes that),
    /// but no Speaker may mix voices.
    @Test func timing() async throws {
        let (folder, clips) = try #require(speakerEnvironment())
        let conversation = try await Conversation(clips: clips)
        let repeats = Int((300 / conversation.duration).rounded(.up))
        let track = AudioTrack(samples: Array([[Float]](repeating: conversation.track.samples, count: repeats).joined()))
        let minutes = Double(track.samples.count) / AudioTrack.sampleRate / 60
        let transcriber = try await CohereMetalTranscriber(bundle: ModelBundle(folder: folder, origin: .customFolder))
        let diarizer = FluidAudioDiarizer(modelsDirectory: Self.modelsDirectory)
        try await diarizer.prepare()

        let clock = ContinuousClock()
        var diarization: Diarization?
        let diarizing = try await clock.measure { diarization = try await diarizer.diarize(track.samples) { _ in } }
        var transcript: Transcript?
        let finalizing = try await clock.measure {
            transcript = try await Finalizer(transcriber: transcriber, diarizer: diarizer)
                .finalize(tracks: [track], language: .auto, prior: Transcript(title: "", language: .auto))
        }

        let perHour = 60 / minutes
        print(String(format: "Audio: %.1f min", minutes))
        print("Diarization alone: \(diarizing) → \(diarizing * perHour) per hour, \(diarization?.turns.count ?? 0) turns")
        print("Finalize (diarization alongside transcription): \(finalizing) → \(finalizing * perHour) per hour, \(transcript?.utterances.flatMap(\.words).count ?? 0) words")
        for speaker in transcript?.speakers ?? [] {
            let utterances = transcript?.utterances.filter { $0.speaker == speaker.id } ?? []
            let voices = Set(utterances.map { conversation.voice(at: (($0.start + $0.end) / 2).truncatingRemainder(dividingBy: conversation.duration)) })
            print("Speaker \(speaker.id): \(utterances.count) utterances, \(String(format: "%.1f", utterances.reduce(0) { $0 + $1.end - $1.start })) s, voices \(voices.sorted())")
            #expect(voices.count == 1, "Speaker \(speaker.id) mixes voices")
        }
    }
}

/// Voices taking turns: the first half of every clip in order, then the second halves.
private struct Conversation {
    let track: AudioTrack
    /// Where each turn starts and which voice (the clip's index) it is.
    private let turns: [(start: TimeInterval, voice: Int)]

    var duration: TimeInterval { Double(track.samples.count) / AudioTrack.sampleRate }

    init(clips: [URL]) async throws {
        precondition(clips.count >= 2, "ESCRIBA_SPEAKER_CLIPS needs a clip for each of at least two voices")
        var halves: [[[Float]]] = []
        for clip in clips {
            let samples = try await AudioDecoder.decode(clip).samples
            let cut = ChunkPlan.ranges(in: samples, maxLength: samples.count * 6 / 10, searchLength: samples.count * 3 / 10)[0].upperBound
            halves.append([Array(samples[..<cut]), Array(samples[cut...])])
        }
        let breath = [Float](repeating: 0, count: Int(0.3 * AudioTrack.sampleRate))
        var samples: [Float] = []
        var turns: [(TimeInterval, Int)] = []
        for half in 0..<2 {
            for voice in clips.indices {
                turns.append((Double(samples.count) / AudioTrack.sampleRate, voice))
                samples += halves[voice][half]
                samples += breath
            }
        }
        track = AudioTrack(samples: samples)
        self.turns = turns
    }

    func voice(at time: TimeInterval) -> Int {
        turns.last { $0.start <= time }?.voice ?? turns[0].voice
    }
}

private func speakerEnvironment() -> (folder: URL, clips: [URL])? {
    let env = ProcessInfo.processInfo.environment
    guard let folder = env["ESCRIBA_MODEL_FOLDER"], let clips = env["ESCRIBA_SPEAKER_CLIPS"] else { return nil }
    return (URL(filePath: folder, directoryHint: .isDirectory), clips.split(separator: ":").map { URL(filePath: String($0)) })
}

