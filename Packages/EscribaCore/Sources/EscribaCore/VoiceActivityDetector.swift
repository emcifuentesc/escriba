import FluidAudio
import Foundation

/// Tells speech from silence, frame by frame, for the Draft Transcript of a Live Session.
public protocol VoiceActivityDetector: Sendable {
    /// Samples per frame, 16 kHz mono.
    var frameLength: Int { get }
    /// A listener with fresh memory, for one track until it pauses. Loads the model on first use.
    func listener() async throws -> any VoiceActivityListener
}

/// Remembers what one track sounded like so far, since speech is judged in context.
public protocol VoiceActivityListener: Sendable {
    /// The probability that `frame` holds speech. `frame` is `frameLength` samples, or fewer at a pause.
    mutating func speechProbability(_ frame: [Float]) async throws -> Float
}

/// Silero VAD through FluidAudio, on the Neural Engine.
public actor SileroVoiceActivity: VoiceActivityDetector {
    public static var defaultModelsDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Escriba/models/vad", directoryHint: .isDirectory)
    }

    /// Core ML loads and predicts synchronously inside FluidAudio's async API, so its work runs here and never holds
    /// the cooperative pool (see `FluidAudioDiarizer.executor`).
    private static let executor = QueueTaskExecutor(label: "SileroVoiceActivity")

    public nonisolated let frameLength = VadManager.chunkSize

    private let modelsDirectory: URL
    private var loading: Task<VadManager, any Error>?

    public init(modelsDirectory: URL = SileroVoiceActivity.defaultModelsDirectory) {
        self.modelsDirectory = modelsDirectory
    }

    public func listener() async throws -> any VoiceActivityListener {
        Listener(manager: try await manager(), state: VadStreamState.initial())
    }

    private func manager() async throws -> VadManager {
        if let loading { return try await loading.value }
        let task = Task(executorPreference: Self.executor) { [modelsDirectory] in
            try await VadManager(modelDirectory: modelsDirectory)
        }
        loading = task
        do {
            return try await task.value
        } catch {
            loading = nil
            throw error
        }
    }

    private struct Listener: VoiceActivityListener {
        let manager: VadManager
        var state: VadStreamState

        mutating func speechProbability(_ frame: [Float]) async throws -> Float {
            let (manager, state) = (manager, state)
            let result = try await withTaskExecutorPreference(SileroVoiceActivity.executor) {
                try await manager.processStreamingChunk(frame, state: state)
            }
            self.state = result.state
            return result.probability
        }
    }
}
