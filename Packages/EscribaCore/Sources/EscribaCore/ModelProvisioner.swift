import CryptoKit
import Foundation

/// A folder holding every file the engine loads.
public struct ModelBundle: Sendable, Equatable {
    public enum Origin: Sendable, Equatable {
        /// Downloaded from the manifest's pinned revision and checked against its SHA-256 sums.
        case pinned(revision: String)
        /// Chosen by the user in Settings. Only checked for the presence of the files.
        case customFolder
    }

    public let folder: URL
    public let origin: Origin
}

public enum ModelProvisioningEvent: Sendable, Equatable {
    /// Bytes on disk across the whole bundle, including files already downloaded.
    case downloading(completedBytes: Int64, totalBytes: Int64)
    /// A downloaded file didn't match its SHA-256. It was deleted and is downloaded once more.
    case checksumMismatch(path: String)
}

public enum ModelProvisionerError: Error, Equatable {
    /// The manifest has no Hugging Face repo and revision yet, and no custom model folder is set.
    case notPublished
    case customFolderMissingFiles(folder: URL, missing: [String])
    /// A file still didn't match its SHA-256 after downloading it again.
    case checksumMismatch(path: String)
    case unexpectedStatus(Int, path: String)
}

/// Makes sure a usable model bundle is on disk. Downloads land in `<path>` under a `.partial` folder and are moved
/// into the bundle only after their SHA-256 matches, so a crash at any point leaves either a verified file or a partial
/// one that the next run resumes.
public final class ModelProvisioner: Sendable {
    public static var defaultModelsDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Escriba/models", directoryHint: .isDirectory)
    }

    /// Events from `ensureModel()`. It finishes when `ensureModel()` returns, so use one provisioner per call.
    public let progress: AsyncStream<ModelProvisioningEvent>

    private let manifest: ModelManifest
    private let customFolder: URL?
    private let modelsDirectory: URL
    private let http: any HTTPClient
    private let continuation: AsyncStream<ModelProvisioningEvent>.Continuation

    public init(
        manifest: ModelManifest,
        customFolder: URL?,
        modelsDirectory: URL = ModelProvisioner.defaultModelsDirectory,
        http: any HTTPClient = URLSessionHTTPClient()
    ) {
        self.manifest = manifest
        self.customFolder = customFolder
        self.modelsDirectory = modelsDirectory
        self.http = http
        (progress, continuation) = AsyncStream.makeStream()
    }

    public func ensureModel() async throws -> ModelBundle {
        defer { continuation.finish() }

        if let customFolder {
            return try checkCustomFolder(customFolder)
        }
        guard case .published(let pinned) = manifest.publication else {
            throw ModelProvisionerError.notPublished
        }
        return try await provision(pinned)
    }

    private func checkCustomFolder(_ folder: URL) throws -> ModelBundle {
        let missing = manifest.files.map(\.path).filter {
            !FileManager.default.fileExists(atPath: folder.appending(path: $0).path)
        }
        guard missing.isEmpty else {
            throw ModelProvisionerError.customFolderMissingFiles(folder: folder, missing: missing)
        }
        return ModelBundle(folder: folder, origin: .customFolder)
    }

    private func provision(_ pinned: ModelManifest.PinnedRevision) async throws -> ModelBundle {
        let folder = modelsDirectory.appending(path: pinned.revision, directoryHint: .isDirectory)
        let totalBytes = manifest.files.reduce(0) { $0 + $1.size }
        var completedBytes: Int64 = 0
        for file in manifest.files {
            try await ensureFile(file, in: folder, from: pinned) { written in
                continuation.yield(.downloading(completedBytes: completedBytes + written, totalBytes: totalBytes))
            }
            completedBytes += file.size
        }
        continuation.yield(.downloading(completedBytes: totalBytes, totalBytes: totalBytes))
        return ModelBundle(folder: folder, origin: .pinned(revision: pinned.revision))
    }

    private func ensureFile(
        _ file: ModelManifest.File,
        in folder: URL,
        from pinned: ModelManifest.PinnedRevision,
        onProgress: (Int64) -> Void
    ) async throws {
        let fileManager = FileManager.default
        let destination = folder.appending(path: file.path)
        if fileManager.fileExists(atPath: destination.path) {
            if try Self.sha256(of: destination) == file.sha256 { return }
            try fileManager.removeItem(at: destination)
        }

        let partial = folder.appending(path: ".partial", directoryHint: .isDirectory).appending(path: file.path)
        try fileManager.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        for attempt in 1...2 {
            try await download(file, from: pinned.url(for: file), to: partial, onProgress: onProgress)
            if try Self.sha256(of: partial) == file.sha256 {
                try fileManager.moveItem(at: partial, to: destination)
                return
            }
            try fileManager.removeItem(at: partial)
            if attempt == 1 { continuation.yield(.checksumMismatch(path: file.path)) }
        }
        throw ModelProvisionerError.checksumMismatch(path: file.path)
    }

    /// Brings `partial` up to the file's full size, resuming from whatever is already there.
    private func download(
        _ file: ModelManifest.File,
        from url: URL,
        to partial: URL,
        onProgress: (Int64) -> Void
    ) async throws {
        let fileManager = FileManager.default
        var offset = (try? fileManager.attributesOfItem(atPath: partial.path)[.size] as? Int64) ?? 0
        if offset > file.size {
            try fileManager.removeItem(at: partial)
            offset = 0
        }
        if offset == file.size { return }
        if !fileManager.fileExists(atPath: partial.path) {
            fileManager.createFile(atPath: partial.path, contents: nil)
        }

        let response = try await http.get(url, fromByte: offset > 0 ? offset : nil)
        let handle = try FileHandle(forWritingTo: partial)
        defer { try? handle.close() }
        switch response.statusCode {
        case 206 where offset > 0:
            try handle.seekToEnd()
        case 200:
            try handle.truncate(atOffset: 0)
            offset = 0
        default:
            throw ModelProvisionerError.unexpectedStatus(response.statusCode, path: file.path)
        }

        onProgress(offset)
        for try await chunk in response.body {
            try handle.write(contentsOf: chunk)
            offset += Int64(chunk.count)
            onProgress(offset)
        }
        try Task.checkCancellation()
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
