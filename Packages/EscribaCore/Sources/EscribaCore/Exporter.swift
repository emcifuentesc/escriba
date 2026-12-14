import Foundation

/// A portable file format a **Transcript** can be **Export**ed to.
public enum ExportFormat: String, CaseIterable, Sendable {
    case markdown
    case plainText
    case srt
    case vtt
    case json

    public var fileExtension: String {
        switch self {
        case .markdown: "md"
        case .plainText: "txt"
        case .srt: "srt"
        case .vtt: "vtt"
        case .json: "json"
        }
    }

    public var displayName: String {
        switch self {
        case .markdown: "Markdown"
        case .plainText: "Plain Text"
        case .srt: "SubRip Subtitles (SRT)"
        case .vtt: "WebVTT Subtitles (VTT)"
        case .json: "JSON"
        }
    }
}

/// How subtitle cues are cut from word timestamps.
public struct ExportOptions: Sendable, Equatable {
    public var maxCharactersPerLine: Int
    public var maxLinesPerCue: Int
    public var maxCueDuration: TimeInterval

    public init(maxCharactersPerLine: Int = 42, maxLinesPerCue: Int = 2, maxCueDuration: TimeInterval = 7) {
        self.maxCharactersPerLine = maxCharactersPerLine
        self.maxLinesPerCue = maxLinesPerCue
        self.maxCueDuration = maxCueDuration
    }
}

/// Renders a Transcript as a file's contents. Pure: the caller decides where the result is written.
public enum Exporter {
    public static func export(_ transcript: Transcript, format: ExportFormat, options: ExportOptions = .init()) -> String {
        switch format {
        case .markdown: markdown(transcript)
        case .plainText: plainText(transcript)
        case .srt: srt(transcript, options: options)
        case .vtt: vtt(transcript, options: options)
        case .json: json(transcript)
        }
    }

    /// The file name an Export suggests, the title with its extension. Path separators would make it a folder, so
    /// they become dashes.
    public static func fileName(for transcript: Transcript, format: ExportFormat) -> String {
        let name = transcript.title.replacing(/[\/:]/, with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(name.isEmpty ? "Transcript" : name).\(format.fileExtension)"
    }

    private static func markdown(_ transcript: Transcript) -> String {
        let paragraphs = transcript.utterances.map { utterance in
            "**\(speakerName(utterance, in: transcript))** [\(clock(utterance.start))]\n\(utterance.text)"
        }
        return (["# \(transcript.title)"] + summaryBlocks(transcript) + paragraphs).joined(separator: "\n\n") + "\n"
    }

    /// A Summary section ahead of a `## Transcript` heading, or nothing for a Transcript that has no Summary.
    /// `owner` renders an action item's owner, so Obsidian can link it.
    static func summaryBlocks(_ transcript: Transcript, owner: (String) -> String = { $0 }) -> [String] {
        guard let summary = transcript.summary else { return [] }
        var blocks = ["## Summary"]
        if !summary.overview.isEmpty { blocks.append(summary.overview) }
        if !summary.keyPoints.isEmpty {
            blocks += ["### Key points", summary.keyPoints.map { "- \($0)" }.joined(separator: "\n")]
        }
        if !summary.actionItems.isEmpty {
            let items = summary.actionItems.map { item in
                "- [ ] \(item.task)" + (item.owner.map { " (\(owner($0)))" } ?? "")
            }
            blocks += ["### Action items", items.joined(separator: "\n")]
        }
        return blocks + ["## Transcript"]
    }

    private static func plainText(_ transcript: Transcript) -> String {
        let paragraphs = transcript.utterances.map { utterance in
            "\(speakerName(utterance, in: transcript)) [\(clock(utterance.start))]\n\(utterance.text)"
        }
        return ([transcript.title] + paragraphs).joined(separator: "\n\n") + "\n"
    }

    private static func srt(_ transcript: Transcript, options: ExportOptions) -> String {
        cues(transcript, options: options).enumerated().map { index, cue in
            var lines = cue.lines
            if let speaker = cue.speaker { lines[0] = "\(speaker): \(lines[0])" }
            return "\(index + 1)\n\(timestamp(cue.start, separator: ",")) --> \(timestamp(cue.end, separator: ","))\n"
                + lines.joined(separator: "\n") + "\n"
        }.joined(separator: "\n")
    }

    private static func vtt(_ transcript: Transcript, options: ExportOptions) -> String {
        let blocks = cues(transcript, options: options).map { cue in
            var lines = cue.lines.map(escapeVTT)
            if let speaker = cue.speaker { lines[0] = "<v \(escapeVTT(speaker))>\(lines[0])" }
            return "\(timestamp(cue.start, separator: ".")) --> \(timestamp(cue.end, separator: "."))\n"
                + lines.joined(separator: "\n") + "\n"
        }
        return (["WEBVTT\n"] + blocks).joined(separator: "\n")
    }

    private static func json(_ transcript: Transcript) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        // Every stored property is a string, number, date, data, or array of those, and non-finite floats
        // have a string form, so encoding cannot fail.
        let data = try! encoder.encode(transcript)
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    // MARK: Cues

    struct Cue: Equatable {
        let start: TimeInterval
        let end: TimeInterval
        /// Set only when the Transcript has more than one Speaker.
        let speaker: String?
        let lines: [String]
    }

    /// Cues never span Utterances. Utterances with word timestamps are cut at the line, line-count and duration
    /// limits; Utterances without them become a single cue.
    static func cues(_ transcript: Transcript, options: ExportOptions) -> [Cue] {
        let speakerIDs = Set(transcript.utterances.map(\.speaker))
        return transcript.utterances.flatMap { utterance -> [Cue] in
            let speaker = speakerIDs.count > 1 ? speakerName(utterance, in: transcript) : nil
            guard !utterance.words.isEmpty else {
                let lines = wrap(words(utterance.text), width: options.maxCharactersPerLine)
                guard !lines.isEmpty else { return [] }
                return [Cue(start: utterance.start, end: utterance.end, speaker: speaker, lines: lines)]
            }

            var cues: [Cue] = []
            var pending: [TimedWord] = []
            func flush() {
                guard let first = pending.first, let last = pending.last else { return }
                cues.append(Cue(start: first.start, end: last.end, speaker: speaker,
                                lines: wrap(pending.flatMap { words($0.text) }, width: options.maxCharactersPerLine)))
                pending = []
            }
            for word in utterance.words where !words(word.text).isEmpty {
                if let first = pending.first {
                    let candidate = wrap((pending + [word]).flatMap { words($0.text) }, width: options.maxCharactersPerLine)
                    if candidate.count > options.maxLinesPerCue || word.end - first.start > options.maxCueDuration {
                        flush()
                    }
                }
                pending.append(word)
            }
            flush()
            return cues
        }
    }

    /// Greedy line breaking. A word longer than the width gets a line of its own.
    static func wrap(_ words: [String], width: Int) -> [String] {
        var lines: [String] = []
        for word in words {
            if let last = lines.last, last.count + 1 + word.count <= width {
                lines[lines.count - 1] = last + " " + word
            } else {
                lines.append(word)
            }
        }
        return lines
    }

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    // MARK: Formatting

    private static func speakerName(_ utterance: Utterance, in transcript: Transcript) -> String {
        (transcript.speaker(utterance.speaker) ?? Speaker(id: utterance.speaker)).name
    }

    private static func milliseconds(_ seconds: TimeInterval) -> Int {
        max(0, Int((seconds * 1000).rounded()))
    }

    /// `hh:mm:ss`, for text formats.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = milliseconds(seconds) / 1000
        return String(format: "%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }

    /// `hh:mm:ss,mmm` for SRT, `hh:mm:ss.mmm` for WebVTT.
    static func timestamp(_ seconds: TimeInterval, separator: Character) -> String {
        let ms = milliseconds(seconds)
        let total = ms / 1000
        return String(format: "%02d:%02d:%02d%@%03d", total / 3600, total / 60 % 60, total % 60, String(separator), ms % 1000)
    }

    private static func escapeVTT(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
