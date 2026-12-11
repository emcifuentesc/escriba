import Foundation

/// A running Live Session: the Source App's sound and the microphone, each written to its own track in the Library
/// as it is recorded. Its language is fixed when it starts, whatever happens to the Active Language meanwhile.
@MainActor
public final class LiveSessionRecording {
    public nonisolated static let microphoneTrack = LibraryTrack(role: .me, fileName: "Microphone.caf")
    public nonisolated static let sourceAppTrack = LibraryTrack(role: .diarized, fileName: "Source App.caf")

    public let id: UUID
    public let sourceApp: SourceApp
    public let language: Language
    public let startedAt: Date
    public let folder: URL

    private let microphone = MicrophoneStream()
    private let microphoneRecorder: TrackRecorder
    private let sourceAppRecorder: TrackRecorder
    private var tap: SourceAppTap?

    /// Starts recording both tracks into `folder`, which is created. On failure nothing keeps recording.
    public init(id: UUID = UUID(), sourceApp: SourceApp, language: Language, folder: URL) throws {
        self.id = id
        self.sourceApp = sourceApp
        self.language = language
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        microphoneRecorder = try TrackRecorder(url: folder.appending(path: Self.microphoneTrack.fileName))
        sourceAppRecorder = try TrackRecorder(url: folder.appending(path: Self.sourceAppTrack.fileName))

        let sourceAppRecorder = sourceAppRecorder
        let microphoneRecorder = microphoneRecorder
        tap = try SourceAppTap(sourceApp) { sourceAppRecorder.append($0) }
        do {
            try microphone.start { microphoneRecorder.append($0) }
        } catch {
            tap?.stop()
            throw error
        }
        startedAt = .now
    }

    /// Stops both tracks, waits for them to reach the disk, and returns the Transcript to Finalize: no Utterances yet,
    /// and the two tracks it keeps in the Library.
    public func stop() async throws -> Transcript {
        tap?.stop()
        tap = nil
        microphone.stop()
        try await microphoneRecorder.finish()
        try await sourceAppRecorder.finish()
        return Transcript(
            id: id,
            title: "\(sourceApp.name), \(startedAt.formatted(date: .abbreviated, time: .shortened))",
            createdAt: startedAt,
            language: language,
            libraryTracks: [Self.microphoneTrack, Self.sourceAppTrack]
        )
    }
}

/// Finalize for a Live Session: reads its tracks back from the Library and Finalizes them together, the microphone as
/// **Me** and the Source App diarized.
public struct LiveSessionFinalizer: Sendable {
    private let finalizer: Finalizer

    public init(transcriber: any Transcriber, diarizer: any Diarizer) {
        finalizer = Finalizer(transcriber: transcriber, diarizer: diarizer)
    }

    /// `folder` holds the files `recorded.libraryTracks` names. Also writes their mix there for playback
    /// (`Library.liveSessionMixFileName`). `progress` covers the Finalize pass, from 0 to 1.
    @concurrent
    public func run(
        _ recorded: Transcript,
        folder: URL,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> Transcript {
        let tracks = try await Self.tracks(of: recorded, in: folder)
        let mix = try TrackRecorder(url: folder.appending(path: Library.liveSessionMixFileName))
        mix.append(Self.mix(tracks.map(\.samples)))
        try await mix.finish()
        return try await finalizer.finalize(tracks: tracks, language: recorded.language, prior: recorded, progress: progress)
    }

    /// A Live Session's tracks read back from `folder`, each with its role, ready to Finalize again.
    public static func tracks(of transcript: Transcript, in folder: URL) async throws -> [AudioTrack] {
        var tracks: [AudioTrack] = []
        for track in transcript.libraryTracks {
            let decoded = try await AudioDecoder.decode(folder.appending(path: track.fileName))
            tracks.append(AudioTrack(samples: decoded.samples, role: track.role))
        }
        return tracks
    }

    /// The tracks summed, as long as the longest. Writing clips anything past full scale.
    static func mix(_ tracks: [[Float]]) -> [Float] {
        var mixed = [Float](repeating: 0, count: tracks.map(\.count).max() ?? 0)
        for track in tracks {
            for (index, sample) in track.enumerated() { mixed[index] += sample }
        }
        return mixed
    }
}
