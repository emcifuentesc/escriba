import Foundation

/// What a Transcript says, written by a language model on the Mac: a short overview, the key points, and the action
/// items, each with an owner when a Speaker Label makes clear who will do it.
public struct Summary: Sendable, Equatable, Codable {
    public var overview: String
    public var keyPoints: [String]
    public var actionItems: [ActionItem]

    public struct ActionItem: Sendable, Equatable, Codable {
        public var task: String
        /// The name of the Speaker who will do it: a Speaker Label, or Me. Nil when the Transcript doesn't say.
        public var owner: String?

        public init(task: String, owner: String? = nil) {
            self.task = task
            self.owner = owner
        }
    }

    public init(overview: String = "", keyPoints: [String] = [], actionItems: [ActionItem] = []) {
        self.overview = overview
        self.keyPoints = keyPoints
        self.actionItems = actionItems
    }
}

/// Why a Transcript can't be summarized on this Mac right now.
public enum SummaryUnavailable: Error, Sendable, Equatable {
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    /// The model is still downloading, or not set up yet.
    case modelNotReady
    case unsupportedLanguage(Language)

    public var explanation: String {
        switch self {
        case .deviceNotEligible:
            "This Mac can't run Apple's on-device language model, so it can't summarize."
        case .appleIntelligenceNotEnabled:
            "Summaries use Apple Intelligence. Turn it on in System Settings › Apple Intelligence & Siri, then try again."
        case .modelNotReady:
            "Apple's on-device language model is still downloading. Try again when it's ready."
        case .unsupportedLanguage(let language):
            "Apple's on-device language model can't summarize "
                + (Locale.current.localizedString(forLanguageCode: language.rawValue) ?? language.rawValue) + " yet."
        }
    }
}

/// A language model that writes Summaries. `AppleSummaryModel` runs Apple's on-device model; tests use a fake.
public protocol SummaryModel: Sendable {
    /// Nil when the model can run.
    var unavailability: SummaryUnavailable? { get }
    func supports(_ language: Language) -> Bool
    /// How many tokens one request may hold: instructions, prompt and response together.
    var contextSize: Int { get }
    func tokenCount(_ text: String) async throws -> Int
    /// Streams the Summary as it is written; each element replaces the one before, and the last is complete.
    func summarize(instructions: String, prompt: String) -> AsyncThrowingStream<Summary, any Error>
}

/// Summarizes a Transcript in one request when it fits the model's context, and otherwise in parts: each part of the
/// Transcript is summarized, then the part summaries are summarized, in as many rounds as it takes to fit one request.
public struct Summarizer: Sendable {
    public enum Progress: Sendable, Equatable {
        /// Summarizing part `part` (1-based) of a Transcript too long for one request.
        case reading(part: Int, of: Int)
        /// The final Summary as it is written.
        case writing(Summary)
    }

    /// Tokens kept free in each request for the response and the response's schema.
    static let responseAllowance = 1_200

    let model: any SummaryModel

    public init(model: any SummaryModel) {
        self.model = model
    }

    /// Nil when `transcript` can be summarized now.
    public func unavailability(for transcript: Transcript) -> SummaryUnavailable? {
        if let reason = model.unavailability { return reason }
        return model.supports(transcript.language) ? nil : .unsupportedLanguage(transcript.language)
    }

    public func summarize(_ transcript: Transcript, progress: @Sendable (Progress) -> Void = { _ in }) async throws -> Summary {
        if let reason = unavailability(for: transcript) { throw reason }
        let parts = try await pack(Self.lines(of: transcript), instructions: Self.transcriptInstructions)
        let summary: Summary
        if parts.count <= 1 {
            summary = try await write(instructions: Self.transcriptInstructions, prompt: parts.first ?? "", progress: progress)
        } else {
            var summaries: [String] = []
            for (index, part) in parts.enumerated() {
                progress(.reading(part: index + 1, of: parts.count))
                let partSummary = try await write(instructions: Self.transcriptInstructions, prompt: part)
                summaries.append(Self.text(of: partSummary, part: index + 1, of: parts.count))
            }
            summary = try await combine(summaries, progress: progress)
        }
        return Self.keepingKnownOwners(summary, in: transcript)
    }

    /// Combines part summaries until one request holds them all, then streams the final Summary.
    private func combine(_ summaries: [String], progress: @Sendable (Progress) -> Void) async throws -> Summary {
        var summaries = summaries
        while true {
            let groups = try await pack(summaries, instructions: Self.combiningInstructions)
            if groups.count == 1 {
                return try await write(instructions: Self.combiningInstructions, prompt: groups[0], progress: progress)
            }
            guard groups.count < summaries.count else { throw SummaryFailure.doesNotFit }
            var combined: [String] = []
            for (index, group) in groups.enumerated() {
                let summary = try await write(instructions: Self.combiningInstructions, prompt: group)
                combined.append(Self.text(of: summary, part: index + 1, of: groups.count))
            }
            summaries = combined
        }
    }

    private func write(instructions: String, prompt: String, progress: @Sendable (Progress) -> Void = { _ in }) async throws -> Summary {
        var latest: Summary?
        for try await summary in model.summarize(instructions: instructions, prompt: prompt) {
            latest = summary
            progress(.writing(summary))
        }
        guard let latest else { throw SummaryFailure.empty }
        return latest
    }

    /// Splits `pieces` into prompts that each fit one request beside `instructions`, keeping pieces whole and in order.
    /// A piece too long on its own is cut between words.
    func pack(_ pieces: [String], instructions: String) async throws -> [String] {
        let budget = model.contextSize - Self.responseAllowance - (try await model.tokenCount(instructions))
        guard budget > 0 else { throw SummaryFailure.doesNotFit }
        var prompts: [String] = []
        var current: [String] = []
        var used = 0
        func flush() {
            if !current.isEmpty { prompts.append(current.joined(separator: "\n")) }
            current = []
            used = 0
        }
        for piece in pieces {
            for fitting in try await cut(piece, budget: budget) {
                let tokens = try await model.tokenCount(fitting) + 1
                if used + tokens > budget { flush() }
                current.append(fitting)
                used += tokens
            }
        }
        flush()
        return prompts
    }

    private func cut(_ piece: String, budget: Int) async throws -> [String] {
        guard try await model.tokenCount(piece) + 1 > budget else { return [piece] }
        let words = piece.split(whereSeparator: \.isWhitespace)
        var cuts: [String] = []
        var start = 0
        while start < words.count {
            var end = words.count
            // Halve until the cut fits; a single word always does.
            while end - start > 1, try await model.tokenCount(words[start..<end].joined(separator: " ")) + 1 > budget {
                end = start + (end - start) / 2
            }
            cuts.append(words[start..<end].joined(separator: " "))
            start = end
        }
        return cuts
    }

    // MARK: Prompts

    static let transcriptInstructions = """
        You summarize meeting and recording transcripts. Each line of the transcript is one speaker's turn, \
        as "Name: what they said". Write in the language of the transcript. Give a short overview of two or three \
        sentences, the key points, and the action items. Give an action item an owner only when the transcript makes \
        clear which named speaker will do it, using that speaker's name exactly as written; otherwise leave the owner \
        empty. Never invent facts that aren't in the transcript.
        """

    static let combiningInstructions = """
        You combine the summaries of consecutive parts of one long transcript into a single summary of the whole. \
        Write in the language of the summaries. Give a short overview of two or three sentences, the key points, and \
        the action items, merging repeated ones. Keep each action item's owner as given. Never invent facts that \
        aren't in the summaries.
        """

    /// One line per Utterance, named after its Speaker. Timestamps would spend tokens the summary doesn't use.
    static func lines(of transcript: Transcript) -> [String] {
        transcript.utterances.map { utterance in
            "\((transcript.speaker(utterance.speaker) ?? Speaker(id: utterance.speaker)).name): \(utterance.text)"
        }
    }

    static func text(of summary: Summary, part: Int, of count: Int) -> String {
        var lines = ["Part \(part) of \(count)", "Overview: \(summary.overview)"]
        if !summary.keyPoints.isEmpty {
            lines.append("Key points:")
            lines += summary.keyPoints.map { "- \($0)" }
        }
        if !summary.actionItems.isEmpty {
            lines.append("Action items:")
            lines += summary.actionItems.map { item in "- \(item.task)" + (item.owner.map { " (owner: \($0))" } ?? "") }
        }
        return lines.joined(separator: "\n")
    }

    /// An owner must be a Speaker the user named, or Me. Generic "Speaker 2" names, and names the model made up,
    /// don't say who will do it.
    static func keepingKnownOwners(_ summary: Summary, in transcript: Transcript) -> Summary {
        let named = Set(transcript.speakers.filter { $0.label != nil || $0.role == .me }.map(\.name))
        var summary = summary
        summary.actionItems = summary.actionItems.map { item in
            var item = item
            if let owner = item.owner?.trimmingCharacters(in: .whitespaces), named.contains(owner) {
                item.owner = owner
            } else {
                item.owner = nil
            }
            return item
        }
        return summary
    }
}

public enum SummaryFailure: LocalizedError, Equatable {
    /// The part summaries never fit one request, or the instructions alone fill the context.
    case doesNotFit
    /// The model finished without writing anything.
    case empty

    public var errorDescription: String? {
        switch self {
        case .doesNotFit: "This Transcript is too long for the language model to summarize."
        case .empty: "The language model didn't write a summary. Try again."
        }
    }
}
