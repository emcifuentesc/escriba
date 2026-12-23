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

    /// FluidAudio's async API blocks inside: Core ML models load and embedding batches predict synchronously, and VBx
    /// clusters on the calling thread. Its work runs here so it never holds the cooperative pool, which the
    /// transcriber and the app need meanwhile (the same starvation hung CI in AudioDecoder).
    private static let executor = QueueTaskExecutor(label: "FluidAudioDiarizer")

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

    public func diarize(_ samples: [Float], speakerCount: Int?, progress: @escaping @Sendable (Double) -> Void) async throws -> Diarization {
        let pipeline = try await pipeline(progress: { _ in })
        return try await withTaskExecutorPreference(Self.executor) {
            try await pipeline.diarize(samples, speakerCount: speakerCount, progress: progress)
        }
    }

    private func pipeline(progress: @escaping @Sendable (Double) -> Void) async throws -> Pipeline {
        if let loading { return try await loading.value }
        let task = Task(executorPreference: Self.executor) { [modelsDirectory] in
            try await Pipeline.load(from: modelsDirectory, progress: progress)
        }
        loading = task
        do {
            return try await task.value
        } catch {
            loading = nil
            throw error
        }
    }

    /// FluidAudio's models aren't marked Sendable, but nothing writes to them once they are loaded.
    private struct Pipeline: @unchecked Sendable {
        let models: OfflineDiarizerModels

        static func load(from directory: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> Pipeline {
            let models = try await OfflineDiarizerModels.load(from: directory) { progress($0.fractionCompleted) }
            return Pipeline(models: models)
        }

        /// VBx's prior was tuned in pyannote's recipe with a segmentation window every 1 s. FluidAudio steps every
        /// 2 s for speed, which halves the embeddings, so each one counts twice as much here (Fa 0.07 → 0.14).
        /// Otherwise a voice with a single short turn has too little evidence and is merged into another voice.
        ///
        /// The later values hear more and more voices. They are for finding as many as the user counted.
        private static let evidenceWeights = [2, 3, 4, 6].map { $0 * OfflineDiarizerConfig.Clustering.community.warmStartFa }

        /// Seconds a voice must speak to count as one of the user's Speakers. Less is often a scrap of another voice.
        private static let minSpeech: TimeInterval = 5

        func diarize(_ samples: [Float], speakerCount: Int?, progress: @escaping @Sendable (Double) -> Void) async throws -> Diarization {
            let prepared = try await manager(evidenceWeight: Self.evidenceWeights[0]).prepare(audio: samples) { done, total in
                progress(Double(done) / Double(max(total, 1)))
            }
            var heard = Self.diarization(try manager(evidenceWeight: Self.evidenceWeights[0]).cluster(prepared))
            guard let speakerCount else { return heard }
            // FluidAudio can be given the count too, but it then clusters again with K-means, which mixed up voices it
            // had told apart (ADR 0004).
            for weight in Self.evidenceWeights.dropFirst() where heard.spoken.values.count(where: { $0 >= Self.minSpeech }) < speakerCount {
                try Task.checkCancellation()
                heard = Self.diarization(try manager(evidenceWeight: weight).cluster(prepared))
            }
            return heard.merged(downTo: speakerCount)
        }

        private func manager(evidenceWeight: Double) -> OfflineDiarizerManager {
            var config = OfflineDiarizerConfig()
            config.clustering.warmStartFa = evidenceWeight
            let manager = OfflineDiarizerManager(config: config)
            manager.initialize(models: models)
            return manager
        }

        private static func diarization(_ result: DiarizationResult) -> Diarization {
            Diarization(
                turns: result.segments.map {
                    Diarization.Turn(speakerKey: $0.speakerId, start: TimeInterval($0.startTimeSeconds), end: TimeInterval($0.endTimeSeconds))
                },
                embeddings: result.speakerDatabase ?? [:]
            )
        }
    }
}

/// Runs a task's nonisolated async code on a concurrent dispatch queue instead of the cooperative pool. Dispatch adds
/// threads when one blocks, so blocking calls there don't starve other tasks.
final class QueueTaskExecutor: TaskExecutor {
    private let queue: DispatchQueue

    init(label: String) {
        queue = DispatchQueue(label: label, qos: .userInitiated, attributes: .concurrent)
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}
