import Foundation

/// The speech models Escriba offers. Each has its own manifest in the app's resources.
public enum SpeechModel: String, CaseIterable, Sendable {
    /// Cohere Transcribe 2.0 Nano, the default.
    case nano
    /// Cohere Transcribe 2.0 (2.15B): fewer errors, a larger download, slower and more memory.
    case large

    public var manifestName: String {
        switch self {
        case .nano: "model-manifest"
        case .large: "model-manifest-large"
        }
    }
}

/// What the models folder holds of one model.
public enum StoredModel: Sendable, Equatable {
    case none
    /// An unfinished download, which the next one resumes.
    case partial
    case complete
}

/// The downloaded bundles, one folder per pinned revision.
public struct ModelStore: Sendable {
    private let modelsDirectory: URL

    public init(modelsDirectory: URL = ModelProvisioner.defaultModelsDirectory) {
        self.modelsDirectory = modelsDirectory
    }

    /// Looks only at which files are there; `ModelProvisioner` checks their contents before they are used.
    public func state(of manifest: ModelManifest) -> StoredModel {
        guard let folder = folder(for: manifest), FileManager.default.fileExists(atPath: folder.path) else { return .none }
        let hasEveryFile = manifest.files.allSatisfy {
            FileManager.default.fileExists(atPath: folder.appending(path: $0.path).path)
        }
        return hasEveryFile ? .complete : .partial
    }

    /// Deletes the bundle and any unfinished download of it.
    public func delete(_ manifest: ModelManifest) throws {
        guard let folder = folder(for: manifest), FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    private func folder(for manifest: ModelManifest) -> URL? {
        guard case .published(let pinned) = manifest.publication else { return nil }
        return modelsDirectory.appending(path: pinned.revision, directoryHint: .isDirectory)
    }
}
