import Foundation

public struct ModelSettings {
    static let customFolderKey = "model.customFolder"
    static let modelKey = "model.speechModel"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The model to use when there is no custom folder.
    public var model: SpeechModel {
        get { defaults.string(forKey: Self.modelKey).flatMap(SpeechModel.init(rawValue:)) ?? .nano }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.modelKey) }
    }

    /// A folder with an exported bundle to use instead of downloading the pinned one.
    public var customFolder: URL? {
        get { defaults.string(forKey: Self.customFolderKey).map { URL(filePath: $0, directoryHint: .isDirectory) } }
        nonmutating set { defaults.set(newValue?.path, forKey: Self.customFolderKey) }
    }
}
