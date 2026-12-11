import Foundation
import Synchronization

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
    private let microphoneLevel = LevelMeter()
    private let sourceAppLevel = LevelMeter()
    private var tap: SourceAppTap?

    /// Starts recording both tracks into `folder`, which is created. On failure nothing keeps recording.
    public init(id: UUID = UUID(), sourceApp: SourceApp, language: Language, folder: URL) throws {
        self.id = id
        self.sourceApp = sourceApp
        self.language = language
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let queue = DispatchQueue(label: "LiveSessionRecording.\(id)", qos: .userInitiated)
        microphoneRecorder = try TrackRecorder(url: folder.appending(path: Self.microphoneTrack.fileName), queue: queue)
        sourceAppRecorder = try TrackRecorder(url: folder.appending(path: Self.sourceAppTrack.fileName), queue: queue)
        startedAt = .now
        try startSources()
    }

    /// Stops both sources and keeps the tracks open, so paused time is left out of them (ADR 0005). The shorter
    /// track is padded with silence to the end of the longer, so what `resume` records starts at the same moment in
    /// both.
    public func pause() {
        stopSources()
        TrackRecorder.alignEnds([microphoneRecorder, sourceAppRecorder])
    }

    /// Restarts both sources after `pause`. On failure neither is running.
    public func resume() throws {
        try startSources()
    }

    /// The RMS of each track since the previous call.
    public func levels() -> TrackLevels {
        TrackLevels(microphone: microphoneLevel.take(), sourceApp: sourceAppLevel.take())
    }

    /// Stops both tracks, waits for them to reach the disk, and returns the Transcript to Finalize: no Utterances yet,
    /// and the two tracks it keeps in the Library.
    public func stop() async throws -> Transcript {
        stopSources()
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

    private func startSources() throws {
        let (sourceAppRecorder, sourceAppLevel) = (sourceAppRecorder, sourceAppLevel)
        let (microphoneRecorder, microphoneLevel) = (microphoneRecorder, microphoneLevel)
        tap = try SourceAppTap(sourceApp) { samples in
            sourceAppLevel.add(samples)
            sourceAppRecorder.append(samples)
        }
        do {
            try microphone.start { samples in
                microphoneLevel.add(samples)
                microphoneRecorder.append(samples)
            }
        } catch {
            stopSources()
            throw error
        }
    }

    private func stopSources() {
        tap?.stop()
        tap = nil
        microphone.stop()
    }
}

/// Adds up a track's loudness on its audio thread until it is read.
final class LevelMeter: Sendable {
    private let sums = Mutex<(squares: Float, count: Int)>((0, 0))

    func add(_ samples: [Float]) {
        let squares = samples.reduce(0) { $0 + $1 * $1 }
        sums.withLock {
            $0.squares += squares
            $0.count += samples.count
        }
    }

    /// The RMS of the samples added since the last call; 0 when there were none.
    func take() -> Float {
        sums.withLock { sums in
            defer { sums = (0, 0) }
            return sums.count == 0 ? 0 : (sums.squares / Float(sums.count)).squareRoot()
        }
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
