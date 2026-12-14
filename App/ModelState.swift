import EscribaCore
import Foundation
import Observation
import os

/// Provisions the model on launch and loads it into a `Transcriber`.
@MainActor @Observable
final class ModelState {
    enum Phase: Equatable {
        case checking
        case downloading(percent: Int)
        case loading
        case ready
        case notPublished
        case failed(String)
    }

    private(set) var phase: Phase = .checking {
        didSet {
            if case .downloading = phase, case .downloading = oldValue { return }
            Self.log.info("Model phase: \(String(describing: self.phase), privacy: .public)")
        }
    }
    private(set) var transcriber: (any Transcriber)?
    private(set) var customFolder: URL?

    private static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "model")

    @ObservationIgnored private let settings = ModelSettings()
    @ObservationIgnored private var provisioning: Task<Void, Never>?

    init() {
        customFolder = settings.customFolder
    }

    func setCustomFolder(_ folder: URL?) {
        settings.customFolder = folder
        customFolder = folder
        provision()
    }

    /// Waits while the model is still being checked, downloaded or loaded, as it is right after launch.
    /// Nil when it isn't available.
    func readyTranscriber() async throws -> (any Transcriber)? {
        while true {
            if let transcriber { return transcriber }
            switch phase {
            case .checking, .downloading, .loading: try await Task.sleep(for: .milliseconds(250))
            case .ready, .notPublished, .failed: return nil
            }
        }
    }

    /// The model isn't published or failed to download or load, so nothing can be transcribed until the user acts.
    var isUnavailable: Bool {
        switch phase {
        case .notPublished, .failed: true
        case .checking, .downloading, .loading, .ready: false
        }
    }

    func provision() {
        let previous = provisioning
        previous?.cancel()
        provisioning = Task {
            await previous?.value
            await run()
        }
    }

    private func run() async {
        phase = .checking
        transcriber = nil
        do {
            let provisioner = ModelProvisioner(manifest: try Self.bundledManifest(), customFolder: customFolder)
            let progress = Task { [weak self] in
                for await event in provisioner.progress {
                    guard case .downloading(let completed, let total) = event else { continue }
                    let percent = Int(completed * 100 / max(total, 1))
                    if self?.phase != .downloading(percent: percent) {
                        self?.phase = .downloading(percent: percent)
                    }
                }
            }
            let bundle: ModelBundle
            do {
                bundle = try await provisioner.ensureModel()
                await progress.value
            } catch {
                await progress.value
                throw error
            }
            try Task.checkCancellation()
            phase = .loading
            let transcriber = try await CohereMetalTranscriber(bundle: bundle)
            try Task.checkCancellation()
            self.transcriber = transcriber
            phase = .ready
        } catch is CancellationError {
        } catch ModelProvisionerError.notPublished {
            phase = .notPublished
        } catch {
            phase = .failed(Self.describe(error))
        }
    }

    private static func bundledManifest() throws -> ModelManifest {
        let url = Bundle.main.url(forResource: "model-manifest", withExtension: "json")!
        return try ModelManifest(json: Data(contentsOf: url))
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case ModelProvisionerError.customFolderMissingFiles(let folder, let missing):
            "\(folder.lastPathComponent) is missing \(missing.formatted())."
        case ModelProvisionerError.checksumMismatch(let path):
            "\(path) was damaged twice while downloading. Check your connection and try again."
        case ModelProvisionerError.unexpectedStatus(let status, let path):
            "The server answered \(status) for \(path)."
        default:
            error.localizedDescription
        }
    }
}
