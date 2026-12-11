import FluidAudio
import Foundation

/// Diarization by FluidAudio's offline pipeline: pyannote segmentation, WeSpeaker embeddings and VBx clustering over
/// the whole track, on the Neural Engine.
public actor FluidAudioDiarizer: Diarizer {
    public static var defaultModelsDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Escriba/models/diarization", directoryHint: .isDirectory)
    }

    /// The Hugging Face revision the models are downloaded from. The FluidAudio release Escriba pins fixes it, and
    /// FluidAudio downloads again when the cache was filled from a different one.
    public static var modelRevision: String { Repo.diarizer.revision }

    private let modelsDirectory: URL
    private var loading: Task<Pipeline, any Error>?

    public init(modelsDirectory: URL = FluidAudioDiarizer.defaultModelsDirectory) {
        self.modelsDirectory = modelsDirectory
    }

    /// Downloads the models on first use, then loads them. Later calls return at once. `progress` gets the fraction
    /// done, from 0 to 1.
    public func prepare(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        _ = try await pipeline(progress: progress)
    }

    public func diarize(_ samples: [Float], progress: @escaping @Sendable (Double) -> Void) async throws -> Diarization {
        let pipeline = try await pipeline(progress: { _ in })
        let result = try await pipeline.manager.process(audio: samples) { done, total in
            progress(Double(done) / Double(max(total, 1)))
        }
        return Diarization(
            turns: result.segments.map {
                Diarization.Turn(speakerKey: $0.speakerId, start: TimeInterval($0.startTimeSeconds), end: TimeInterval($0.endTimeSeconds))
            },
            embeddings: result.speakerDatabase ?? [:]
        )
    }

    private func pipeline(progress: @escaping @Sendable (Double) -> Void) async throws -> Pipeline {
        if let loading { return try await loading.value }
        let directory = modelsDirectory
        let task = Task {
            let models = try await OfflineDiarizerModels.load(from: directory) { progress($0.fractionCompleted) }
            let manager = OfflineDiarizerManager()
            manager.initialize(models: models)
            return Pipeline(manager: manager)
        }
        loading = task
        do {
            return try await task.value
        } catch {
            loading = nil
            throw error
        }
    }

    /// FluidAudio's manager isn't marked Sendable, but it only writes its state in `initialize`, before it is shared.
    private struct Pipeline: @unchecked Sendable {
        let manager: OfflineDiarizerManager
    }
}
