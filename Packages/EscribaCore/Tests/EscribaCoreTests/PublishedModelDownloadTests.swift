import Foundation
import Testing
@testable import EscribaCore

/// Downloads the published bundles from Hugging Face with the real provisioner.
/// Set `ESCRIBA_LIVE_DOWNLOAD_DIR` to a scratch folder to run it; interrupt and rerun to exercise resume.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ESCRIBA_LIVE_DOWNLOAD_DIR"] != nil))
struct PublishedModelDownloadTests {
    @Test(arguments: SpeechModel.allCases) func committedManifestDownloadsAndVerifies(model: SpeechModel) async throws {
        let directory = URL(filePath: ProcessInfo.processInfo.environment["ESCRIBA_LIVE_DOWNLOAD_DIR"]!, directoryHint: .isDirectory)
        let manifest = try ModelManifest(json: Data(contentsOf: ModelManifestTests.repoRoot.appending(path: "App/Resources/\(model.manifestName).json")))
        guard case .published(let pinned) = manifest.publication else {
            Issue.record("manifest is not published")
            return
        }

        let bundle = try await ModelProvisioner(manifest: manifest, customFolder: nil, modelsDirectory: directory).ensureModel()

        #expect(bundle.origin == .pinned(revision: pinned.revision))
        for file in manifest.files {
            #expect(FileManager.default.fileExists(atPath: bundle.folder.appending(path: file.path).path))
        }
    }
}
