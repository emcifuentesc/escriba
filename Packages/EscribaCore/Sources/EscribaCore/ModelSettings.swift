import Foundation

public struct ModelSettings {
    static let customFolderKey = "model.customFolder"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// A folder with an exported bundle to use instead of downloading the pinned one.
    public var customFolder: URL? {
        get { defaults.string(forKey: Self.customFolderKey).map { URL(filePath: $0, directoryHint: .isDirectory) } }
        nonmutating set { defaults.set(newValue?.path, forKey: Self.customFolderKey) }
    }
}
