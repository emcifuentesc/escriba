import Foundation

public struct LanguageSettings {
    static let setKey = "language.set"
    static let activeKey = "language.active"
    static let shortcutKey = "language.shortcut"
    static let legacyHotkeyKey = "language.hotkey"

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

    /// The shortcut that cycles the **Active Language**. Unknown or damaged values fall back to the default.
    public var shortcut: KeyCombination {
        get {
            if let data = defaults.data(forKey: Self.shortcutKey) {
                return (try? JSONDecoder().decode(KeyCombination.self, from: data)) ?? .languageCycleDefault
            }
            return defaults.string(forKey: Self.legacyHotkeyKey).flatMap { Self.legacyHotkeys[$0] } ?? .languageCycleDefault
        }
        nonmutating set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.shortcutKey)
            defaults.removeObject(forKey: Self.legacyHotkeyKey)
        }
    }

    /// Before shortcuts could be recorded, one of four fixed choices was stored by name.
    static let legacyHotkeys: [String: KeyCombination] = [
        "controlOptionL": .languageCycleDefault,
        "controlOptionK": try! KeyCombination(keyCode: 40, modifiers: [.control, .option]),
        "controlShiftL": try! KeyCombination(keyCode: 37, modifiers: [.control, .shift]),
        "controlOptionCommandL": try! KeyCombination(keyCode: 37, modifiers: [.control, .option, .command]),
    ]
}
