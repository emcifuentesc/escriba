import Foundation
import Testing
@testable import EscribaCore

/// Finalize of a Live Session: the microphone track is always **Me** and never reaches the diarizer.
@Suite struct MeAttributionTests {
    /// The Source App: two voices taking turns, w0–w2 then w3–w5.
    static let sourceApp = AudioTrack(samples: DiarizationTests.sixWords.track.samples, role: .diarized)
    /// The microphone: two words the Source App never says, w10 at 0.5–0.9 s and w11 at 2.9–3.3 s, over the Source
    /// App's words.
    static let microphone = AudioTrack(samples: SyntheticSpeech(gaps: [2]).track.samples.map { $0 == 0 ? 0 : $0 + 0.01 }, role: .me)

    static func finalize(_ tracks: [AudioTrack], _ diarizer: any Diarizer) async throws -> Transcript {
        try await Finalizer(transcriber: WordSampleTranscriber(), diarizer: diarizer)
            .finalize(tracks: tracks, language: .spanish, prior: Transcript(title: "Weekly sync", language: .spanish))
    }

    @Test func everyMicrophoneUtteranceIsMeAndTheSourceAppIsDiarized() async throws {
        let diarizer = ScriptedDiarizer([("A", 0.4, 2.2), ("B", 2.2, 4.0)], embeddings: ["A": [1], "B": [2]])

        let transcript = try await Self.finalize([Self.microphone, Self.sourceApp], diarizer)

        let me = try #require(transcript.speakers.first { $0.name == "Me" })
        #expect(me.embedding == nil)
        let others = transcript.speakers.filter { $0.id != me.id }
        #expect(others.map(\.name).sorted() == ["Speaker 2", "Speaker 3"])
        #expect(Set(others.compactMap(\.embedding)) == [[1], [2]])

        let mine = transcript.utterances.filter { $0.speaker == me.id }
        #expect(mine.map(\.text) == ["w10", "w11"])
        #expect(transcript.utterances.filter { $0.speaker != me.id }.map(\.text) == ["w0 w1 w2", "w3 w4 w5"])
        #expect(transcript.utterances.map(\.start) == transcript.utterances.map(\.start).sorted())
    }

    /// The microphone hears the Source App's six words, then Me says w6: only w6 is Me's.
    @Test func theSourceAppHeardByTheMicrophoneIsNotMe() async throws {
        let echoThenMe = AudioTrack(samples: SyntheticSpeech(gaps: [0.2, 0.2, 0.2, 0.2, 0.2, 0.5]).track.samples, role: .me)

        let transcript = try await Self.finalize([echoThenMe, Self.sourceApp], OneVoiceDiarizer())

        let me = try #require(transcript.speakers.first { $0.role == .me })
        #expect(transcript.utterances.filter { $0.speaker == me.id }.map(\.text) == ["w6"])
        #expect(transcript.utterances.filter { $0.speaker != me.id }.map(\.text) == ["w0 w1 w2 w3 w4 w5"])
        #expect(transcript.speakers.map(\.name) == ["Speaker 1", "Me"])
    }

    @Test func onlyTheSourceAppTrackIsDiarized() async throws {
        let diarizer = ScriptedDiarizer([("A", 0, 10)])

        _ = try await Self.finalize([Self.microphone, Self.sourceApp], diarizer)

        #expect(diarizer.receivedLengths == [Self.sourceApp.samples.count])
    }

    @Test(arguments: [nil, 3]) func theDiarizerLooksForTheSpeakersTheUserCounted(count: Int?) async throws {
        let diarizer = ScriptedDiarizer([("A", 0, 10)])
        let prior = Transcript(title: "Weekly sync", language: .spanish, speakerCount: count)

        let transcript = try await Finalizer(transcriber: WordSampleTranscriber(), diarizer: diarizer)
            .finalize(tracks: [Self.microphone, Self.sourceApp], language: .spanish, prior: prior)

        #expect(diarizer.receivedSpeakerCounts == [count])
        #expect(transcript.speakerCount == count)
    }

    /// The diarizer would split the microphone in two if it were asked; Me stays one Speaker.
    @Test func meIsOneSpeakerWhateverTheDiarizerWouldHear() async throws {
        let diarizer = ScriptedDiarizer([("A", 0, 1), ("B", 1, 10)])

        let transcript = try await Self.finalize([Self.microphone], diarizer)

        #expect(transcript.speakers == [Speaker(id: 1, role: .me)])
        #expect(transcript.utterances.allSatisfy { $0.speaker == 1 })
    }

    @Test func aSilentMicrophoneStillGivesMe() async throws {
        let silence = AudioTrack(samples: [Float](repeating: 0, count: 16_000), role: .me)

        let transcript = try await Self.finalize([silence, Self.sourceApp], OneVoiceDiarizer())

        #expect(transcript.speakers.map(\.name) == ["Speaker 1", "Me"])
        #expect(transcript.utterances.allSatisfy { $0.speaker == 1 })
    }

    @Test func aRecordedSessionIsReadBackFromItsFolderAndMixedForPlayback() async throws {
        let folder = URL.temporaryDirectory.appending(path: "EscribaCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (track, audio) in [(LiveSessionRecording.microphoneTrack, Self.microphone), (LiveSessionRecording.sourceAppTrack, Self.sourceApp)] {
            let writer = try TrackFileWriter(url: folder.appending(path: track.fileName))
            try writer.append(audio.samples)
            try writer.close()
        }
        let recorded = Transcript(
            title: "Weekly sync",
            language: .spanish,
            libraryTracks: [LiveSessionRecording.microphoneTrack, LiveSessionRecording.sourceAppTrack]
        )

        let transcript = try await LiveSessionFinalizer(transcriber: WordSampleTranscriber(), diarizer: OneVoiceDiarizer())
            .run(recorded, folder: folder)

        let me = try #require(transcript.speakers.first { $0.name == "Me" })
        #expect(transcript.utterances.filter { $0.speaker == me.id }.map(\.text) == ["w10", "w11"])
        #expect(transcript.utterances.filter { $0.speaker != me.id }.map(\.text) == ["w0 w1 w2 w3 w4 w5"])
        let mix = try await AudioDecoder.decode(folder.appending(path: Library.liveSessionMixFileName))
        #expect(mix.samples.count == max(Self.microphone.samples.count, Self.sourceApp.samples.count))
    }

    /// Writes each track to a new session folder; a nil track is left out of it.
    static func sessionFolder(_ tracks: [(LibraryTrack, [Float]?)]) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "EscribaCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for case let (track, samples?) in tracks {
            let writer = try TrackFileWriter(url: folder.appending(path: track.fileName))
            try writer.append(samples)
            try writer.close()
        }
        return folder
    }

    static let recorded = Transcript(
        title: "Weekly sync",
        language: .spanish,
        libraryTracks: [LiveSessionRecording.microphoneTrack, LiveSessionRecording.sourceAppTrack]
    )

    /// A microphone that delivered nothing leaves a track with no samples, or none at all.
    @Test(arguments: [[Float](), nil])
    func aMicrophoneTrackWithNoAudioFinalizesWithTheSourceAppAlone(microphone: [Float]?) async throws {
        let folder = try Self.sessionFolder([
            (LiveSessionRecording.microphoneTrack, microphone),
            (LiveSessionRecording.sourceAppTrack, Self.sourceApp.samples),
        ])

        let transcript = try await LiveSessionFinalizer(transcriber: WordSampleTranscriber(), diarizer: OneVoiceDiarizer())
            .run(Self.recorded, folder: folder)

        #expect(transcript.stage == .finalized)
        #expect(transcript.speakers.map(\.name) == ["Speaker 1", "Me"])
        #expect(transcript.utterances.map(\.text) == ["w0 w1 w2 w3 w4 w5"])
        #expect(transcript.utterances.allSatisfy { $0.speaker == 1 })
        let mix = try await AudioDecoder.decode(folder.appending(path: Library.liveSessionMixFileName))
        #expect(mix.samples.count == Self.sourceApp.samples.count)
    }

    @Test func aSessionWithNoAudioOnEitherTrackFinalizesEmpty() async throws {
        let folder = try Self.sessionFolder([
            (LiveSessionRecording.microphoneTrack, []),
            (LiveSessionRecording.sourceAppTrack, []),
        ])

        let transcript = try await LiveSessionFinalizer(transcriber: WordSampleTranscriber(), diarizer: OneVoiceDiarizer())
            .run(Self.recorded, folder: folder)

        #expect(transcript.stage == .finalized)
        #expect(transcript.utterances.isEmpty)
        #expect(transcript.speakers == [Speaker(id: 1, role: .me)])
    }

    @Test func aDamagedTrackStillFails() async throws {
        let folder = try Self.sessionFolder([(LiveSessionRecording.sourceAppTrack, Self.sourceApp.samples)])
        try Data(repeating: 0x2A, count: 4_096).write(to: folder.appending(path: LiveSessionRecording.microphoneTrack.fileName))

        await #expect(throws: AudioDecoderError.self) {
            try await LiveSessionFinalizer.tracks(of: Self.recorded, in: folder)
        }
    }

    @Test func theMixIsTheSumOfTheTracksAsLongAsTheLongest() {
        #expect(LiveSessionFinalizer.mix([[0.25, 0.5], [0.25, -0.5, 0.75]]) == [0.5, 0, 0.75])
    }

    @Test func theTranscriptKeepsItsLibraryTracks() async throws {
        let tracks = [LibraryTrack(role: .me, fileName: "Microphone.caf"), LibraryTrack(role: .diarized, fileName: "Source App.caf")]
        let prior = Transcript(title: "Weekly sync", language: .spanish, libraryTracks: tracks)

        let transcript = try await Finalizer(transcriber: WordSampleTranscriber(), diarizer: OneVoiceDiarizer())
            .finalize(tracks: [Self.microphone, Self.sourceApp], language: .spanish, prior: prior)

        #expect(transcript.libraryTracks == tracks)
    }
}
