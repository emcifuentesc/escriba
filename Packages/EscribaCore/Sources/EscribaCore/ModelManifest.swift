import Foundation

/// A pinned model bundle the app downloads, as described by its `SpeechModel`'s manifest.
public struct ModelManifest: Sendable, Equatable {
    public struct File: Sendable, Equatable {
        public let path: String
        /// Lowercase hex SHA-256 of the file's contents.
        public let sha256: String
        public let size: Int64
    }

    public struct PinnedRevision: Sendable, Equatable {
        /// `owner/name` of the Hugging Face model repo.
        public let repo: String
        /// The full commit hash of the repo, so the files can never change under the app.
        public let revision: String

        public func url(for file: File) -> URL {
            URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(file.path)")!
        }
    }

    public enum Publication: Sendable, Equatable {
        /// The bundle has been exported but not uploaded yet, so there is nothing to download.
        case unpublished
        case published(PinnedRevision)
    }

    /// The cohere-metal commit the bundle is checked with, whose `tools/export.py` writes these weights. The app must
    /// pin the same commit.
    public let cohereMetalCommit: String
    public let publication: Publication
    public let files: [File]
    public var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }

    public init(json: Data) throws(ModelManifestError) {
        let raw: RawManifest
        do {
            raw = try JSONDecoder().decode(RawManifest.self, from: json)
        } catch {
            throw .invalid("not a model manifest: \(error)")
        }

        guard Self.isCommitHash(raw.cohereMetalCommit) else {
            throw .invalid("cohereMetalCommit must be a full commit hash")
        }
        cohereMetalCommit = raw.cohereMetalCommit

        switch (raw.huggingFaceRepo, raw.revision) {
        case (nil, nil):
            publication = .unpublished
        case let (repo?, revision?):
            let parts = repo.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else {
                throw .invalid("huggingFaceRepo must look like owner/name")
            }
            guard Self.isCommitHash(revision) else {
                throw .invalid("revision must be a full commit hash")
            }
            publication = .published(PinnedRevision(repo: repo, revision: revision))
        default:
            throw .invalid("huggingFaceRepo and revision must both be set or both be null")
        }

        guard !raw.files.isEmpty else { throw .invalid("files is empty") }
        files = try raw.files.map { file throws(ModelManifestError) in
            let components = file.path.split(separator: "/", omittingEmptySubsequences: false)
            guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                throw .invalid("file path \(file.path) must be relative and stay inside the bundle")
            }
            guard file.sha256.count == 64, file.sha256.allSatisfy(\.isLowercaseHexDigit) else {
                throw .invalid("sha256 of \(file.path) must be 64 lowercase hex digits")
            }
            guard file.size > 0 else { throw .invalid("size of \(file.path) must be positive") }
            return File(path: file.path, sha256: file.sha256, size: file.size)
        }
        guard Set(files.map(\.path)).count == files.count else {
            throw .invalid("file paths must be unique")
        }
    }

    private static func isCommitHash(_ value: String) -> Bool {
        value.count == 40 && value.allSatisfy(\.isLowercaseHexDigit)
    }

    private struct RawManifest: Decodable {
        struct RawFile: Decodable {
            let path: String
            let sha256: String
            let size: Int64
        }

        let cohereMetalCommit: String
        let huggingFaceRepo: String?
        let revision: String?
        let files: [RawFile]
    }
}

public enum ModelManifestError: Error, Equatable {
    case invalid(String)
}

private extension Character {
    var isLowercaseHexDigit: Bool { isHexDigit && !isUppercase }
}
