import Foundation

/// A Transcript rendered as an Obsidian note: YAML frontmatter, its Summary if it has one, then one paragraph per
/// Utterance.
public enum ObsidianNote {
    /// The frontmatter key holding the Transcript's id. Re-sending finds the note by it, so a renamed Transcript
    /// replaces its earlier note instead of leaving a second one.
    public static let idKey = "escriba-id"
    public static let tags = ["meeting", "escriba"]

    /// What the Transcript was made from, for the `source` property.
    public enum Source: Equatable, Sendable {
        /// The Original File's name; nil once the file can't be found.
        case file(name: String?)
        /// The Source App's name; nil because the Library doesn't keep it yet.
        case liveSession(sourceApp: String?)

        /// Looks up the Original File, which may have moved or been deleted.
        public init(of transcript: Transcript) {
            if !transcript.libraryTracks.isEmpty {
                self = .liveSession(sourceApp: nil)
            } else {
                self = .file(name: transcript.originalFileBookmark.flatMap(OriginalFile.resolve)?.url.lastPathComponent)
            }
        }

        var text: String {
            switch self {
            case .file(let name): name ?? "File Transcription"
            case .liveSession(let app): app.map { "Live Session: \($0)" } ?? "Live Session"
            }
        }
    }

    /// With `wikilinks`, each Speaker Label becomes `[[Label]]`, so the person's note backlinks to every Transcript
    /// they spoke in. Generic "Speaker N" names and Me stay plain: linking them would create notes for nobody, and
    /// a note for the user that every Live Session backlinks to. A suggested label stays plain until the user accepts
    /// it, so a wrong guess never backlinks to someone's note.
    public static func render(_ transcript: Transcript, source: Source, wikilinks: Bool, timeZone: TimeZone = .current) -> String {
        let speakers = transcript.utterances.map(\.speaker).uniqued().map { transcript.speaker($0) ?? Speaker(id: $0) }
        let frontmatter = [
            "---",
            "\(idKey): \(transcript.id.uuidString)",
            "title: \(yaml(transcript.title))",
            "date: \(dateTime(transcript.createdAt, timeZone: timeZone))",
            "duration: \(yaml(Exporter.clock(transcript.duration)))",
            "source: \(yaml(source.text))",
            "language: \(yaml(transcript.language.rawValue))",
            "speakers:" + (speakers.isEmpty ? " []" : speakers.map { "\n  - \(yaml($0.name))" }.joined()),
            "tags:" + tags.map { "\n  - \($0)" }.joined(),
            "---",
        ]
        let paragraphs = transcript.utterances.map { utterance in
            let speaker = transcript.speaker(utterance.speaker) ?? Speaker(id: utterance.speaker)
            return "**\(wikilinks ? link(speaker) : speaker.name)** [\(Exporter.clock(utterance.start))]: \(utterance.text)"
        }
        let summary = Exporter.summaryBlocks(transcript) { owner in
            guard wikilinks, let speaker = transcript.speakers.first(where: { $0.name == owner }) else { return owner }
            return link(speaker)
        }
        let body = ["# \(transcript.title)"] + summary + paragraphs
        return frontmatter.joined(separator: "\n") + "\n\n" + body.joined(separator: "\n\n") + "\n"
    }

    /// `YYYY-MM-DD <title> (<first 8 of the id>).md`. The title loses the characters file systems and Obsidian links
    /// reject, and is cut short enough for any file system. The id keeps two same-day Transcripts with one title apart.
    public static func fileName(for transcript: Transcript, timeZone: TimeZone = .current) -> String {
        let day = dateTime(transcript.createdAt, timeZone: timeZone).prefix(10)
        let shortID = transcript.id.uuidString.prefix(8).lowercased()
        var title = transcript.title
            .replacing(/[\\\/:*?"<>|\[\]#^\p{Cc}]/, with: " ")
            .replacing(/\s+/, with: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        while title.utf8.count > 120 { title.removeLast() }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return "\(day) \(title.isEmpty ? "Transcript" : title) (\(shortID)).md"
    }

    /// The `escriba-id` in a note's frontmatter, if it has one.
    static func id(inNote text: String) -> UUID? {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first == "---" else { return nil }
        for line in lines.dropFirst() {
            if line == "---" { return nil }
            guard line.hasPrefix("\(idKey):") else { continue }
            let value = line.dropFirst(idKey.count + 1).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            return UUID(uuidString: value)
        }
        return nil
    }

    private static func link(_ speaker: Speaker) -> String {
        guard let label = speaker.label, speaker.role != .me, !speaker.isLabelSuggested,
              label.wholeMatch(of: /[^\\\/:*?"<>|\[\]#^\p{Cc}]+/) != nil else { return speaker.name }
        return "[[\(label)]]"
    }

    /// A double-quoted YAML scalar, which every YAML parser reads back as exactly this string: no `key: value`
    /// splitting at colons, and no `no` read as false.
    static func yaml(_ string: String) -> String {
        var quoted = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\\": quoted += "\\\\"
            case "\"": quoted += "\\\""
            case "\n": quoted += "\\n"
            case "\t": quoted += "\\t"
            case "\r": quoted += "\\r"
            default:
                if scalar.properties.generalCategory == .control {
                    quoted += String(format: "\\u%04X", scalar.value)
                } else {
                    quoted.unicodeScalars.append(scalar)
                }
            }
        }
        return quoted + "\""
    }

    /// Local time without an offset, the form Obsidian's date-and-time property reads.
    private static func dateTime(_ date: Date, timeZone: TimeZone) -> String {
        var format = Date.ISO8601FormatStyle(timeZone: timeZone)
        format = format.year().month().day().dateTimeSeparator(.standard).time(includingFractionalSeconds: false)
        return String(date.formatted(format).prefix(19))
    }
}

/// The Obsidian vault and the folder in it that "Send to Obsidian" **Export**s into.
public struct VaultTarget: Sendable, Equatable {
    public let vault: URL
    /// A path inside the vault, without leading or trailing slashes; empty for the vault's top level.
    public let subfolder: String

    public init(vault: URL, subfolder: String) {
        self.vault = vault
        self.subfolder = subfolder.split(separator: "/").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }.joined(separator: "/")
    }

    /// Obsidian names a vault after its folder.
    public var name: String { vault.lastPathComponent }

    public var folder: URL {
        subfolder.isEmpty ? vault : vault.appending(path: subfolder, directoryHint: .isDirectory)
    }

    /// Obsidian keeps its settings in `.obsidian/` at the top of every vault.
    public var isObsidianVault: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: vault.appending(path: ".obsidian").path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    public enum Destination: Equatable, Sendable {
        case new(URL)
        /// A note is already there: one sent from this Transcript before, or one that happens to have its file name.
        case existing(URL)

        public var url: URL {
            switch self {
            case .new(let url), .existing(let url): url
            }
        }
    }

    /// The note this Transcript was sent to before, found by its `escriba-id` in the target folder, so it keeps its
    /// file name after the Transcript is renamed. Otherwise a note named after the Transcript. Notes the user moved
    /// out of the target folder aren't looked for.
    public func destination(for transcript: Transcript, timeZone: TimeZone = .current) -> Destination {
        if let sent = sentNote(for: transcript.id) { return .existing(sent) }
        let url = folder.appending(path: ObsidianNote.fileName(for: transcript, timeZone: timeZone))
        return FileManager.default.fileExists(atPath: url.path) ? .existing(url) : .new(url)
    }

    func sentNote(for id: Transcript.ID) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".md") }.sorted()
            .map { folder.appending(path: $0) }
            .first { note in (try? String(contentsOf: note, encoding: .utf8)).flatMap(ObsidianNote.id(inNote:)) == id }
    }

    /// Creates the target folder if needed and writes the note, replacing any file at `destination`.
    public func write(_ note: String, to destination: Destination) throws {
        try FileManager.default.createDirectory(at: destination.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try note.write(to: destination.url, atomically: true, encoding: .utf8)
    }

    /// `obsidian://open?vault=<name>&file=<path in the vault>`, everything but unreserved characters percent-encoded.
    public func openURL(for note: URL) -> URL {
        let vaultPath = vault.standardizedFileURL.path(percentEncoded: false)
        let notePath = note.standardizedFileURL.path(percentEncoded: false)
        let relative = notePath.hasPrefix(vaultPath) ? String(notePath.dropFirst(vaultPath.count)) : note.lastPathComponent
        let file = relative.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        // File URLs carry decomposed accents; Obsidian names vaults and notes with the composed ones.
        func encode(_ value: String) -> String {
            value.precomposedStringWithCanonicalMapping.addingPercentEncoding(withAllowedCharacters: unreserved)!
        }
        return URL(string: "obsidian://open?vault=\(encode(name))&file=\(encode(file))")!
    }
}

/// The Vault Target and note options, kept in the user defaults.
public struct ObsidianSettings {
    public static let vaultKey = "obsidian.vault"
    public static let subfolderKey = "obsidian.subfolder"
    public static let wikilinksKey = "obsidian.wikilinks"
    public static let opensNoteKey = "obsidian.opensNote"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Nil until the user chooses a vault folder.
    public var vaultTarget: VaultTarget? {
        guard let path = defaults.string(forKey: Self.vaultKey), !path.isEmpty else { return nil }
        return VaultTarget(vault: URL(filePath: path, directoryHint: .isDirectory), subfolder: defaults.string(forKey: Self.subfolderKey) ?? "")
    }

    /// On unless the user turned it off.
    public var wikilinks: Bool { defaults.object(forKey: Self.wikilinksKey) as? Bool ?? true }

    /// Whether a sent note is opened afterwards. On unless the user turned it off.
    public var opensNote: Bool { defaults.object(forKey: Self.opensNoteKey) as? Bool ?? true }
}

private extension Sequence where Element: Hashable {
    func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}
