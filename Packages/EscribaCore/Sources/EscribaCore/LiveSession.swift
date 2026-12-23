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
    private var liveDraft: LiveDraft?

    /// The Draft Transcript so far: Me from the start, then each Utterance as it is transcribed.
    public private(set) var draft: Transcript

    /// Starts recording both tracks into `folder`, which is created. On failure nothing keeps recording.
    /// With `drafting`, also builds the Draft Transcript, handing `onDraft` each Utterance as it joins it and how long
    /// after its speech ended it arrived (nil when a pause or Stop ended it).
    public init(
        id: UUID = UUID(),
        sourceApp: SourceApp,
        language: Language,
        speakerCount: Int? = nil,
        folder: URL,
        drafting: Drafting? = nil,
        onDraft: @escaping @MainActor (Transcript, Utterance, Duration?) -> Void = { _, _, _ in }
    ) throws {
        self.id = id
        self.sourceApp = sourceApp
        self.language = language
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let queue = DispatchQueue(label: "LiveSessionRecording.\(id)", qos: .userInitiated)
        microphoneRecorder = try TrackRecorder(url: folder.appending(path: Self.microphoneTrack.fileName), queue: queue)
        sourceAppRecorder = try TrackRecorder(url: folder.appending(path: Self.sourceAppTrack.fileName), queue: queue)
        startedAt = .now
        draft = Transcript(
            id: id,
            title: "\(sourceApp.name), \(startedAt.formatted(date: .abbreviated, time: .shortened))",
            createdAt: startedAt,
            language: language,
            speakers: [LiveDraft.me],
            libraryTracks: [Self.microphoneTrack, Self.sourceAppTrack],
            speakerCount: speakerCount
        )
        if let drafting {
            liveDraft = LiveDraft(drafting, draft: draft) { [weak self] update in
                await MainActor.run {
                    self?.draft = update.draft
                    onDraft(update.draft, update.utterance, update.latency)
                }
            }
        }
        do {
            try startSources()
        } catch {
            if let liveDraft { Task { _ = await liveDraft.finish() } }
            throw error
        }
    }

    /// Stops both sources and keeps the tracks open, so paused time is left out of them (ADR 0005). The shorter
    /// track is padded with silence to the end of the longer, so what `resume` records starts at the same moment in
    /// both.
    public func pause() {
        stopSources()
        TrackRecorder.alignEnds([microphoneRecorder, sourceAppRecorder])
        liveDraft?.pause()
    }

    /// Restarts both sources after `pause`. On failure neither is running.
    public func resume() throws {
        try startSources()
    }

    /// Whether the microphone has sent no audio for `MicrophoneStream.stallAfter` while recording.
    public var microphoneIsStalled: Bool { microphone.isStalled }

    public func restartMicrophone() {
        microphone.restart(because: "it sent no audio")
    }

    /// The RMS of each track since the previous call.
    public func levels() -> TrackLevels {
        TrackLevels(microphone: microphoneLevel.take(), sourceApp: sourceAppLevel.take())
    }

    /// Stops both tracks, waits for them to reach the disk and for the last Utterances to join the draft, and returns
    /// the Draft Transcript to Finalize, with the two tracks it keeps in the Library.
    public func stop() async throws -> Transcript {
        stopSources()
        try await microphoneRecorder.finish()
        try await sourceAppRecorder.finish()
        if let liveDraft { draft = await liveDraft.finish() }
        return draft
    }

    private func startSources() throws {
        let (sourceAppRecorder, sourceAppLevel, sourceAppFeed) = (sourceAppRecorder, sourceAppLevel, liveDraft?.sourceApp)
        let (microphoneRecorder, microphoneLevel, microphoneFeed) = (microphoneRecorder, microphoneLevel, liveDraft?.microphone)
        let start = ContinuousClock.now
        let (sourceAppTimeline, microphoneTimeline) = (TrackTimeline(startingAt: start), TrackTimeline(startingAt: start))
        tap = try SourceAppTap(sourceApp) { captured in
            sourceAppLevel.add(captured)
            let samples = sourceAppTimeline.place(captured, arrivedAt: .now)
            sourceAppRecorder.append(samples)
            sourceAppFeed?.append(samples)
        }
        do {
            // What the Source App recorded during the gap is silence on the microphone, so the tracks stay in step.
            try microphone.start(onRestart: { TrackRecorder.alignEnds([microphoneRecorder, sourceAppRecorder]) }) { captured in
                microphoneLevel.add(captured)
                let samples = microphoneTimeline.place(captured, arrivedAt: .now)
                microphoneRecorder.append(samples)
                microphoneFeed?.append(samples)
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

    /// A Live Session's tracks read back from `folder`, each with its role, ready to Finalize again. A track that
    /// recorded nothing, such as a microphone that delivered no audio, is empty rather than an error.
    public static func tracks(of transcript: Transcript, in folder: URL) async throws -> [AudioTrack] {
        var tracks: [AudioTrack] = []
        for track in transcript.libraryTracks {
            let url = folder.appending(path: track.fileName)
            let samples = CAF.holdsNoSamples(url) ? [] : try await AudioDecoder.decode(url).samples
            tracks.append(AudioTrack(samples: samples, role: track.role))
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
