import Foundation
import Testing
@testable import EscribaCore

@Suite struct ModelManifestTests {
    static let repoRoot = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .appending(path: "../../../..")
        .standardized

    static let validFile = #"{"path":"weights.bin","sha256":"\#(String(repeating: "0", count: 64))","size":1}"#
    static let commit = String(repeating: "c", count: 40)

    func manifest(repo: String = "null", revision: String = "null", file: String = validFile) throws(ModelManifestError) -> ModelManifest {
        try ModelManifest(json: Data(#"""
        {"cohereMetalCommit":"\#(Self.commit)","huggingFaceRepo":\#(repo),"revision":\#(revision),"files":[\#(file)]}
        """#.utf8))
    }

    @Test(arguments: [
        (SpeechModel.nano, "snakebird/cohere-transcribe-2.0-nano-metal-q8q4"),
        (.large, "snakebird/cohere-transcribe-2.0-metal-q8q4"),
    ])
    func committedManifestIsPublishedAndPinsTheSameCohereMetalCommitAsThePackage(model: SpeechModel, repo: String) throws {
        let json = try Data(contentsOf: Self.repoRoot.appending(path: "App/Resources/\(model.manifestName).json"))
        let packageSwift = try String(contentsOf: Self.repoRoot.appending(path: "Packages/EscribaCore/Package.swift"), encoding: .utf8)

        let manifest = try ModelManifest(json: json)

        guard case .published(let pinned) = manifest.publication else {
            Issue.record("the committed manifest must pin a published Hugging Face revision")
            return
        }
        #expect(pinned.url(for: manifest.files[0]).absoluteString.hasPrefix(
            "https://huggingface.co/\(repo)/resolve/"))
        #expect(Set(manifest.files.map(\.path)) == ["weights.bin", "index.json", "vocab.json", "alignment.json"])
        #expect(packageSwift.contains(#"revision: "\#(manifest.cohereMetalCommit)""#))
    }

    @Test func publishedManifestBuildsResolveURLs() throws {
        let revision = String(repeating: "a", count: 40)
        let manifest = try manifest(repo: #""owner/bundle""#, revision: #""\#(revision)""#)

        guard case .published(let pinned) = manifest.publication else {
            Issue.record("expected published")
            return
        }
        #expect(pinned.url(for: manifest.files[0]).absoluteString
            == "https://huggingface.co/owner/bundle/resolve/\(revision)/weights.bin")
    }

    @Test func repoWithoutRevisionIsInvalid() {
        #expect(throws: ModelManifestError.self) { try manifest(repo: #""owner/bundle""#) }
    }

    @Test func branchNameRevisionIsInvalid() {
        #expect(throws: ModelManifestError.self) { try manifest(repo: #""owner/bundle""#, revision: #""main""#) }
    }

    @Test func pathEscapingTheBundleIsInvalid() {
        let file = #"{"path":"../weights.bin","sha256":"\#(String(repeating: "0", count: 64))","size":1}"#
        #expect(throws: ModelManifestError.self) { try manifest(file: file) }
    }

    @Test func malformedChecksumIsInvalid() {
        let file = #"{"path":"weights.bin","sha256":"ABC","size":1}"#
        #expect(throws: ModelManifestError.self) { try manifest(file: file) }
    }
}

@Suite struct ModelSettingsTests {
    @Test func modelIsNanoUntilAnotherIsChosen() {
        let suiteName = "EscribaCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(ModelSettings(defaults: defaults).model == .nano)
        ModelSettings(defaults: defaults).model = .large
        #expect(ModelSettings(defaults: defaults).model == .large)
    }

    @Test func customFolderPersistsAndClears() {
        let suiteName = "EscribaCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let folder = URL(filePath: "/tmp/model", directoryHint: .isDirectory)

        ModelSettings(defaults: defaults).customFolder = folder
        #expect(ModelSettings(defaults: defaults).customFolder?.path == folder.path)

        ModelSettings(defaults: defaults).customFolder = nil
        #expect(ModelSettings(defaults: defaults).customFolder == nil)
    }
}
