import Foundation

/// A spoken phrase that **Dictation** writes differently, such as "cohere metal" → "cohere-metal".
public struct Replacement: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var spoken: String
    public var written: String

    public init(id: UUID = UUID(), spoken: String, written: String) {
        self.id = id
        self.spoken = spoken
        self.written = written
    }
}

/// What a **Spoken Command** writes.
public enum SpokenCommand: Equatable, Sendable {
    /// Joins the word before it, taking the place of any punctuation the model already put there.
    case mark(String)
    /// Joins the word after it, like Spanish "¿".
    case openingMark(String)
    case lineBreaks(Int)
}

extension SpokenCommand {
    /// The words for each language, in the order Settings lists them. Spellings without accents are matched too.
    public static let words: [Language: [(phrase: String, command: SpokenCommand)]] = [
        .english: [
            ("new line", .lineBreaks(1)),
            ("new paragraph", .lineBreaks(2)),
            ("period", .mark(".")),
            ("full stop", .mark(".")),
            ("comma", .mark(",")),
            ("question mark", .mark("?")),
            ("exclamation mark", .mark("!")),
            ("exclamation point", .mark("!")),
            ("colon", .mark(":")),
            ("semicolon", .mark(";")),
        ],
        .spanish: [
            ("nueva línea", .lineBreaks(1)),
            ("salto de línea", .lineBreaks(1)),
            ("nuevo párrafo", .lineBreaks(2)),
            ("punto", .mark(".")),
            ("punto y seguido", .mark(".")),
            ("coma", .mark(",")),
            ("punto y coma", .mark(";")),
            ("dos puntos", .mark(":")),
            ("abre interrogación", .openingMark("¿")),
            ("cierra interrogación", .mark("?")),
            ("signo de interrogación", .mark("?")),
            ("abre exclamación", .openingMark("¡")),
            ("cierra exclamación", .mark("!")),
            ("signo de exclamación", .mark("!")),
        ],
    ]

    /// With **Auto** the spoken language isn't known, so every language's words apply.
    static func words(for language: Language) -> [(phrase: String, command: SpokenCommand)] {
        language == .auto ? Language.allCases.flatMap { words[$0] ?? [] } : words[language] ?? []
    }
}

/// The user's **Dictation** vocabulary: **Replacements**, and whether **Spoken Commands** are on.
public struct DictationVocabulary: Codable, Equatable, Sendable {
    public var replacements: [Replacement]
    public var commandsEnabled: Bool

    /// Spoken Commands start off: the model already punctuates, and a word like "period" in ordinary speech would
    /// otherwise turn into a mark.
    public init(replacements: [Replacement] = [], commandsEnabled: Bool = false) {
        self.replacements = replacements
        self.commandsEnabled = commandsEnabled
    }

    /// Turns a **Dictation**'s transcript into the text to insert. Phrases match whole words regardless of case, longest
    /// first, in one pass, so one Replacement's output is never matched again. A Replacement wins over a Spoken
    /// Command with the same words.
    public func apply(to text: String, language: Language) -> String {
        var phrases: [String: Phrase] = [:]
        if commandsEnabled {
            for (phrase, command) in SpokenCommand.words(for: language) {
                phrases[Self.key(phrase)] = .command(command)
                phrases[Self.key(phrase.folding(options: .diacriticInsensitive, locale: nil))] = .command(command)
            }
        }
        for replacement in replacements where !Self.key(replacement.spoken).isEmpty {
            phrases[Self.key(replacement.spoken)] = .written(replacement.written)
        }
        guard !phrases.isEmpty, let regex = Self.regex(matching: phrases.keys) else { return text }

        let source = text as NSString
        var writer = Writer()
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            writer.write(source.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            let matched = source.substring(with: match.range)
            cursor = NSMaxRange(match.range)
            switch phrases[Self.key(matched)] {
            case .written(let written):
                writer.writeVerbatim(written)
            case .command(let command):
                writer.perform(command)
                while cursor < source.length, Writer.closingMarks.contains(source.character(at: cursor)) {
                    cursor += 1
                }
            case nil:
                writer.write(matched)
            }
        }
        writer.write(source.substring(from: cursor))
        return writer.text.trimmingCharacters(in: Writer.spaces)
    }

    private enum Phrase {
        case written(String)
        case command(SpokenCommand)
    }

    private static func key(_ phrase: String) -> String {
        phrase.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func regex(matching keys: some Collection<String>) -> NSRegularExpression? {
        let alternatives = keys
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
            .map { $0.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s+") }
        // A hyphen joins a compound ("comma-free"), so it counts as part of the word.
        let pattern = "(?<![\\p{L}\\p{N}-])(?:\(alternatives.joined(separator: "|")))(?![\\p{L}\\p{N}-])"
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
}

/// Builds the inserted text, joining marks to their words and capitalizing after a sentence ends.
private struct Writer {
    static let spaces = CharacterSet(charactersIn: " \t")
    static let closingMarks = Set(",.;:!?".utf16)
    private static let sentenceEnds: Set<String> = [".", "?", "!"]

    private(set) var text = ""
    private var capitalizesNext = false
    private var dropsLeadingSpace = false

    mutating func write(_ piece: String) {
        var piece = Substring(piece)
        if dropsLeadingSpace {
            piece = piece.drop { $0 == " " || $0 == "\t" }
        }
        guard !piece.isEmpty else { return }
        dropsLeadingSpace = false
        if capitalizesNext, let first = piece.firstIndex(where: { !$0.isWhitespace }) {
            capitalizesNext = false
            if piece[first].isLetter {
                piece = piece[..<first] + piece[first].uppercased() + piece[piece.index(after: first)...]
            }
        }
        text += piece
    }

    /// A Replacement's written form is kept exactly as the user typed it, even at the start of a sentence.
    mutating func writeVerbatim(_ written: String) {
        capitalizesNext = false
        write(written)
    }

    mutating func perform(_ command: SpokenCommand) {
        switch command {
        case .mark(let mark):
            trimTrailing { $0 == " " || $0 == "\t" || Self.closingMarks.contains($0.utf16.first!) }
            text += mark
            capitalizesNext = Self.sentenceEnds.contains(mark)
            dropsLeadingSpace = false
        case .openingMark(let mark):
            let before = text.last { $0 != " " && $0 != "\t" }
            capitalizesNext = capitalizesNext || before.map { $0.isNewline || Self.sentenceEnds.contains(String($0)) } ?? true
            text += mark
            dropsLeadingSpace = true
        case .lineBreaks(let count):
            trimTrailing { $0 == " " || $0 == "\t" }
            text += String(repeating: "\n", count: count)
            capitalizesNext = true
            dropsLeadingSpace = true
        }
    }

    private mutating func trimTrailing(while predicate: (Character) -> Bool) {
        while let last = text.last, predicate(last) {
            text.removeLast()
        }
    }
}
