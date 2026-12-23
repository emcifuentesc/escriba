import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import EscribaCore

@Suite struct ModelProvisionerTests {
    static let revision = String(repeating: "ab", count: 20)
    static let contents: [String: Data] = [
        "index.json": Data("{\"config\":{}}".utf8),
        "weights.bin": Data((0..<10_000).map { UInt8($0 % 251) }),
    ]

    let modelsDirectory: URL
    let manifest: ModelManifest
    let http = FakeHTTPClient(contents: Self.contents)

    init() throws {
        modelsDirectory = URL.temporaryDirectory.appending(path: "EscribaCoreTests-\(UUID().uuidString)")
        manifest = try ModelManifest(json: Self.manifestJSON(published: true))
    }

    var bundleFolder: URL { modelsDirectory.appending(path: Self.revision, directoryHint: .isDirectory) }

    func provisioner(customFolder: URL? = nil, manifest: ModelManifest? = nil) -> ModelProvisioner {
        ModelProvisioner(
            manifest: manifest ?? self.manifest,
            customFolder: customFolder,
            modelsDirectory: modelsDirectory,
            http: http
        )
    }

    func expectBundleMatchesContents() throws {
        for (path, data) in Self.contents {
            #expect(try Data(contentsOf: bundleFolder.appending(path: path)) == data, "\(path)")
        }
        let partial = bundleFolder.appending(path: ".partial")
        #expect(try FileManager.default.contentsOfDirectory(atPath: partial.path).isEmpty)
    }

    @Test func freshInstallDownloadsEveryFileWithProgress() async throws {
        let provisioner = provisioner()
        let bundle = try await provisioner.ensureModel()
        let events = await provisioner.progress.reduce(into: []) { $0.append($1) }

        #expect(bundle == ModelBundle(folder: bundleFolder, origin: .pinned(revision: Self.revision)))
        try expectBundleMatchesContents()
        #expect(http.requests.map(\.offset) == [nil, nil])
        #expect(http.requests.map(\.url.absoluteString).contains(
            "https://huggingface.co/escriba/test-bundle/resolve/\(Self.revision)/weights.bin"
        ))
        #expect(events.last == .downloading(completedBytes: 10_013, totalBytes: 10_013))
    }

    @Test func checksumMismatchIsReportedAndFileIsDownloadedAgain() async throws {
        http.queue(.corrupt, for: "weights.bin")
        let provisioner = provisioner()
        _ = try await provisioner.ensureModel()
        let events = await provisioner.progress.reduce(into: []) { $0.append($1) }

        #expect(events.contains(.checksumMismatch(path: "weights.bin")))
        #expect(http.requests.filter { $0.url.lastPathComponent == "weights.bin" }.count == 2)
        try expectBundleMatchesContents()
    }

    @Test func persistentChecksumMismatchFailsWithoutKeepingTheFile() async throws {
        http.queue(.corrupt, for: "weights.bin")
        http.queue(.corrupt, for: "weights.bin")

        await #expect(throws: ModelProvisionerError.checksumMismatch(path: "weights.bin")) {
            try await provisioner().ensureModel()
        }
        #expect(!FileManager.default.fileExists(atPath: bundleFolder.appending(path: "weights.bin").path))
        #expect(!FileManager.default.fileExists(atPath: bundleFolder.appending(path: ".partial/weights.bin").path))
    }

    @Test func interruptedDownloadResumesWithRangeRequest() async throws {
        http.queue(.dropAfter(4_000), for: "weights.bin")
        await #expect(throws: FakeHTTPClient.ConnectionDropped.self) {
            try await provisioner().ensureModel()
        }

        http.clearRequests()
        _ = try await provisioner().ensureModel()

        #expect(http.requests.map(\.url.lastPathComponent) == ["weights.bin"])
        #expect(http.requests.map(\.offset) == [4_000])
        try expectBundleMatchesContents()
    }

    @Test func cancelledDownloadKeepsPartialFileForResume() async throws {
        http.queue(.stallAfter(4_000), for: "weights.bin")
        let partial = bundleFolder.appending(path: ".partial/weights.bin")
        let task = Task { try await provisioner().ensureModel() }
        while (try? FileManager.default.attributesOfItem(atPath: partial.path)[.size] as? Int64) != 4_000 {
            try await Task.sleep(for: .milliseconds(1))
        }

        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try FileManager.default.attributesOfItem(atPath: partial.path)[.size] as? Int64 == 4_000)
        http.clearRequests()
        _ = try await provisioner().ensureModel()
        #expect(http.requests.map(\.offset) == [4_000])
        try expectBundleMatchesContents()
    }

    @Test func resumeRestartsWhenServerIgnoresRange() async throws {
        http.queue(.dropAfter(4_000), for: "weights.bin")
        _ = try? await provisioner().ensureModel()

        http.queue(.ignoreRange, for: "weights.bin")
        _ = try await provisioner().ensureModel()

        try expectBundleMatchesContents()
    }

    @Test func existingValidBundleIsReturnedWithoutDownloading() async throws {
        _ = try await provisioner().ensureModel()
        http.clearRequests()

        let bundle = try await provisioner().ensureModel()

        #expect(bundle.folder == bundleFolder)
        #expect(http.requests.isEmpty)
    }

    @Test func corruptedFileInBundleIsDownloadedAgain() async throws {
        _ = try await provisioner().ensureModel()
        try Data("tampered".utf8).write(to: bundleFolder.appending(path: "weights.bin"))
        http.clearRequests()

        _ = try await provisioner().ensureModel()

        #expect(http.requests.map(\.url.lastPathComponent) == ["weights.bin"])
        try expectBundleMatchesContents()
    }

    @Test func storeTellsAnUnfinishedDownloadFromACompleteOneAndDeletesBoth() async throws {
        let store = ModelStore(modelsDirectory: modelsDirectory)
        #expect(store.state(of: manifest) == .none)

        http.queue(.dropAfter(4_000), for: "weights.bin")
        _ = try? await provisioner().ensureModel()
        #expect(store.state(of: manifest) == .partial)

        _ = try await provisioner().ensureModel()
        #expect(store.state(of: manifest) == .complete)

        try store.delete(manifest)
        #expect(store.state(of: manifest) == .none)
        #expect(!FileManager.default.fileExists(atPath: bundleFolder.path))
        try store.delete(manifest)
    }

    @Test func customFolderIsUsedInsteadOfDownloading() async throws {
        let custom = modelsDirectory.appending(path: "custom")
        try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
        for path in Self.contents.keys {
            try Data("not checksummed".utf8).write(to: custom.appending(path: path))
        }

        let bundle = try await provisioner(customFolder: custom).ensureModel()

        #expect(bundle == ModelBundle(folder: custom, origin: .customFolder))
        #expect(http.requests.isEmpty)
    }

    @Test func customFolderWithoutModelFilesIsRejected() async throws {
        let custom = modelsDirectory.appending(path: "custom")
        try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
        try Data().write(to: custom.appending(path: "index.json"))

        await #expect(throws: ModelProvisionerError.customFolderMissingFiles(folder: custom, missing: ["weights.bin"])) {
            try await provisioner(customFolder: custom).ensureModel()
        }
    }

    @Test func unpublishedManifestReportsNotPublished() async throws {
        let unpublished = try ModelManifest(json: Self.manifestJSON(published: false))

        await #expect(throws: ModelProvisionerError.notPublished) {
            try await provisioner(manifest: unpublished).ensureModel()
        }
        #expect(http.requests.isEmpty)
    }

    @Test func unpublishedManifestStillAllowsCustomFolder() async throws {
        let unpublished = try ModelManifest(json: Self.manifestJSON(published: false))
        let custom = modelsDirectory.appending(path: "custom")
        try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
        for path in Self.contents.keys {
            try Data().write(to: custom.appending(path: path))
        }

        let bundle = try await provisioner(customFolder: custom, manifest: unpublished).ensureModel()

        #expect(bundle.origin == .customFolder)
    }

    static func manifestJSON(published: Bool) -> Data {
        let files = contents.keys.sorted().map { path in
            let data = contents[path]!
            let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return #"{"path":"\#(path)","sha256":"\#(sha)","size":\#(data.count)}"#
        }
        let source = published
            ? #""huggingFaceRepo":"escriba/test-bundle","revision":"\#(revision)""#
            : #""huggingFaceRepo":null,"revision":null"#
        let commit = String(repeating: "c", count: 40)
        return Data(#"{"cohereMetalCommit":"\#(commit)",\#(source),"files":[\#(files.joined(separator: ","))]}"#.utf8)
    }
}

final class FakeHTTPClient: HTTPClient {
    enum Behavior {
        case corrupt
        case dropAfter(Int)
        /// Sends this many bytes, then never finishes.
        case stallAfter(Int)
        case ignoreRange
    }

    struct Request {
        let url: URL
        let offset: Int64?
    }

    struct ConnectionDropped: Error {}

    private struct State {
        var requests: [Request] = []
        var queued: [String: [Behavior]] = [:]
        var stalled: [AsyncThrowingStream<Data, any Error>.Continuation] = []
    }

    private let contents: [String: Data]
    private let state = Mutex(State())

    init(contents: [String: Data]) {
        self.contents = contents
    }

    var requests: [Request] { state.withLock { $0.requests } }

    func clearRequests() {
        state.withLock { $0.requests = [] }
    }

    /// The next request for `path` behaves this way; later ones are served normally.
    func queue(_ behavior: Behavior, for path: String) {
        state.withLock { $0.queued[path, default: []].append(behavior) }
    }

    func get(_ url: URL, fromByte offset: Int64?) async throws -> HTTPResponse {
        let path = url.lastPathComponent
        let behavior = state.withLock { state in
            state.requests.append(Request(url: url, offset: offset))
            return state.queued[path]?.isEmpty == false ? state.queued[path]!.removeFirst() : nil
        }
        guard let data = contents[path] else {
            return HTTPResponse(statusCode: 404, body: AsyncThrowingStream { $0.finish() })
        }

        var statusCode = 200
        var body = data
        switch behavior {
        case .corrupt:
            body[body.startIndex] ^= 0xFF
        case .ignoreRange:
            break
        case .dropAfter, .stallAfter, nil:
            if let offset {
                statusCode = 206
                body = data.subdata(in: Int(offset)..<data.count)
            }
        }

        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        switch behavior {
        case .dropAfter(let count):
            continuation.yield(body.prefix(count))
            continuation.finish(throwing: ConnectionDropped())
        case .stallAfter(let count):
            continuation.yield(body.prefix(count))
            state.withLock { $0.stalled.append(continuation) }
        default:
            stride(from: 0, to: body.count, by: 1_024).forEach {
                continuation.yield(body.subdata(in: $0..<min($0 + 1_024, body.count)))
            }
            continuation.finish()
        }
        return HTTPResponse(statusCode: statusCode, body: stream)
    }
}
