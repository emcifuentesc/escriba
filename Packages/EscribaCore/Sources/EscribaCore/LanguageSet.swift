import Foundation

/// The languages the user has enabled, optionally including **Auto**. Never empty, always in `Language.allCases` order.
public struct LanguageSet: Equatable, Sendable {
    public let members: [Language]

    public init(_ first: Language, _ others: Language...) {
        self.init(first: first, rest: others)
    }

    private init(first: Language, rest: [Language]) {
        members = Self.ordered([first] + rest)
    }

    /// Nil when `languages` is empty.
    public init?(_ languages: some Sequence<Language>) {
        let members = Self.ordered(languages)
        guard !members.isEmpty else { return nil }
        self.members = members
    }

    public static let `default` = LanguageSet(.english)

    public var first: Language { members[0] }

    public func contains(_ language: Language) -> Bool {
        members.contains(language)
    }

    public func inserting(_ language: Language) -> LanguageSet {
        LanguageSet(first: language, rest: members)
    }

    /// Nil when `language` is the only member.
    public func removing(_ language: Language) -> LanguageSet? {
        LanguageSet(members.filter { $0 != language })
    }

    private static func ordered(_ languages: some Sequence<Language>) -> [Language] {
        let chosen = Set(languages)
        return Language.allCases.filter(chosen.contains)
    }
}

/// The single member of a **Language Set** that **Dictation** transcribes in.
public struct ActiveLanguage: Equatable, Sendable {
    public let set: LanguageSet
    public let language: Language

    /// Falls back to the set's first member when `language` isn't in it.
    public init(_ language: Language, in set: LanguageSet) {
        self.set = set
        self.language = set.contains(language) ? language : set.first
    }

    public static let `default` = ActiveLanguage(.english, in: .default)

    /// The member after this one, wrapping around to the first.
    public func next() -> ActiveLanguage {
        let index = set.members.firstIndex(of: language)!
        return ActiveLanguage(set.members[(index + 1) % set.members.count], in: set)
    }

    /// Keeps the current language when the new set still has it.
    public func with(_ set: LanguageSet) -> ActiveLanguage {
        ActiveLanguage(language, in: set)
    }
}
