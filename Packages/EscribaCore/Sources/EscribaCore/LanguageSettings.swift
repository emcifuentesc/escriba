import Foundation

public struct LanguageSettings {
    static let setKey = "language.set"
    static let activeKey = "language.active"
    static let hotkeyKey = "language.hotkey"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Unknown or missing values fall back to the defaults, so a damaged preference can't empty the **Language Set**.
    public var active: ActiveLanguage {
        get {
            let codes = defaults.stringArray(forKey: Self.setKey) ?? []
            let set = LanguageSet(codes.compactMap(Language.init(rawValue:))) ?? .default
            let language = defaults.string(forKey: Self.activeKey).flatMap(Language.init(rawValue:)) ?? ActiveLanguage.default.language
            return ActiveLanguage(language, in: set)
        }
        nonmutating set {
            defaults.set(newValue.set.members.map(\.rawValue), forKey: Self.setKey)
            defaults.set(newValue.language.rawValue, forKey: Self.activeKey)
        }
    }

    public var hotkey: LanguageHotkey {
        get { defaults.string(forKey: Self.hotkeyKey).flatMap(LanguageHotkey.init(rawValue:)) ?? .default }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.hotkeyKey) }
    }
}
