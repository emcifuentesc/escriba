import EscribaCore
import Foundation
import Observation
import os

/// Provisions the chosen model on launch and loads it into a `Transcriber`, and switches between models.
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

    /// A move to another model. The current one keeps working until the new one has loaded.
    struct Switch: Equatable {
        enum Step: Equatable {
            /// Checking the files or loading them.
            case preparing
            case downloading(percent: Int)
            case failed(String)
        }

        let model: SpeechModel
        var step: Step
    }

    /// Of the model in use, whatever `switching` is doing.
    private(set) var phase: Phase = .checking {
        didSet {
            if case .downloading = phase, case .downloading = oldValue { return }
            Self.log.info("Model phase: \(String(describing: self.phase), privacy: .public)")
        }
    }
    private(set) var transcriber: (any Transcriber)?
    private(set) var customFolder: URL?
    private(set) var switching: Switch?
    private(set) var stored: [SpeechModel: StoredModel] = [:]
    private var chosen: SpeechModel

    /// Nil while a custom folder replaces Escriba's models.
    var inUse: SpeechModel? { customFolder == nil ? chosen : nil }

    private static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "model")

    @ObservationIgnored private let settings = ModelSettings()
    @ObservationIgnored private let modelsDirectory: URL
    @ObservationIgnored private let store: ModelStore
    @ObservationIgnored private var provisioning: Task<Void, Never>?
    /// One at a time, so a cancelled download is done with its files before anything else touches them.
    @ObservationIgnored private var switchTask: Task<Void, Never>?

    init() {
        // `-ModelsDirectory <path>` at launch keeps a trial run's downloads out of the real models folder.
        modelsDirectory = UserDefaults.standard.string(forKey: "ModelsDirectory").map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? ModelProvisioner.defaultModelsDirectory
        store = ModelStore(modelsDirectory: modelsDirectory)
        customFolder = settings.customFolder
        chosen = settings.model
        refreshStored()
    }

    func setCustomFolder(_ folder: URL?) {
        cancelSwitch()
        customFolder = folder
        saveChoice()
        provision()
    }

    /// Downloads the model if needed, loads it, and only then replaces the current one and remembers the choice.
    func use(_ model: SpeechModel) {
        guard model != inUse else { return }
        let previous = switchTask
        previous?.cancel()
        switching = Switch(model: model, step: .preparing)
        switchTask = Task {
            await previous?.value
            await runSwitch(to: model)
            refreshStored()
        }
    }

    /// Keeps what was downloaded, for `use` to resume.
    func cancelSwitch() {
        switchTask?.cancel()
        switching = nil
    }

    func delete(_ model: SpeechModel) {
        guard model != inUse, switching?.model != model || isSwitchFailed else { return }
        if switching?.model == model { switching = nil }
        let previous = switchTask
        switchTask = Task {
            await previous?.value
            do {
                try store.delete(Self.manifest(of: model))
            } catch {
                switching = Switch(model: model, step: .failed(error.localizedDescription))
            }
            refreshStored()
        }
    }

    static func downloadSize(of model: SpeechModel) -> Int64 {
        manifest(of: model).totalSize
    }

    private var isSwitchFailed: Bool {
        if case .failed = switching?.step { true } else { false }
    }

    private func runSwitch(to model: SpeechModel) async {
        do {
            try Task.checkCancellation()
            let provisioner = ModelProvisioner(manifest: Self.manifest(of: model), customFolder: nil, modelsDirectory: modelsDirectory)
            let bundle = try await Self.bundle(from: provisioner) { [weak self] percent in
                self?.switching = Switch(model: model, step: percent < 100 ? .downloading(percent: percent) : .preparing)
            }
            try Task.checkCancellation()
            let loaded = try await CohereMetalTranscriber(bundle: bundle)
            try Task.checkCancellation()
            provisioning?.cancel()
            transcriber = loaded
            phase = .ready
            chosen = model
            customFolder = nil
            saveChoice()
            switching = nil
            Self.log.info("Now using the \(model.rawValue, privacy: .public) model")
        } catch {
            if Task.isCancelled { return }
            Self.log.error("Couldn't switch to \(model.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)")
            switching = Switch(model: model, step: .failed(Self.describe(error)))
        }
    }

    /// A trial run shares the user's settings, so it never writes them.
    private func saveChoice() {
        guard !TrialRun.isActive else { return }
        settings.customFolder = customFolder
        settings.model = chosen
    }

    private func refreshStored() {
        stored = Dictionary(uniqueKeysWithValues: SpeechModel.allCases.map { ($0, store.state(of: Self.manifest(of: $0))) })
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
        if Task.isCancelled { return }
        phase = .checking
        transcriber = nil
        do {
            let provisioner = ModelProvisioner(manifest: Self.manifest(of: chosen), customFolder: customFolder, modelsDirectory: modelsDirectory)
            let bundle = try await Self.bundle(from: provisioner) { [weak self] percent in
                if self?.phase != .downloading(percent: percent) {
                    self?.phase = .downloading(percent: percent)
                }
            }
            refreshStored()
            try Task.checkCancellation()
            phase = .loading
            let transcriber = try await CohereMetalTranscriber(bundle: bundle)
            try Task.checkCancellation()
            self.transcriber = transcriber
            phase = .ready
        } catch where Task.isCancelled {
        } catch ModelProvisionerError.notPublished {
            phase = .notPublished
        } catch {
            phase = .failed(Self.describe(error))
        }
    }

    /// The provisioner's bundle, reporting each percent downloaded. Nothing is reported after the task is cancelled.
    private static func bundle(from provisioner: ModelProvisioner, onPercent: @escaping @MainActor (Int) -> Void) async throws -> ModelBundle {
        async let progress: Void = {
            for await event in provisioner.progress {
                guard case .downloading(let completed, let total) = event else { continue }
                await MainActor.run {
                    if !Task.isCancelled { onPercent(Int(completed * 100 / max(total, 1))) }
                }
            }
        }()
        let bundle = try await provisioner.ensureModel()
        await progress
        return bundle
    }

    /// The manifests ship with the app and are checked by a test, so one that doesn't parse is a build mistake.
    private static func manifest(of model: SpeechModel) -> ModelManifest {
        manifests[model]!
    }

    private static let manifests: [SpeechModel: ModelManifest] = Dictionary(uniqueKeysWithValues: SpeechModel.allCases.map {
        let url = Bundle.main.url(forResource: $0.manifestName, withExtension: "json")!
        return ($0, try! ModelManifest(json: Data(contentsOf: url)))
    })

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
