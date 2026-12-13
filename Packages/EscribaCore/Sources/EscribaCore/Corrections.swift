import Foundation

/// Why a correction was refused.
public enum CorrectionError: Error, Equatable, Sendable {
    /// Speakers in a Draft Transcript are temporary, so nothing about them can be corrected until Finalize.
    case draft
    case unknownSpeaker(Speaker.ID)
    case unknownUtterance(Int)
    /// Merging a Speaker into itself.
    case sameSpeaker
    /// **Me** is the microphone track and every other Speaker the Source App's, so merging across them would claim the
    /// Source App's voices as Me (or lose Me). Reassigning a single Utterance stays possible.
    case mergingMe
    case emptyText
}

/// The record of what the user corrected in one Transcript, kept as its current outcome rather than as a history:
/// each entry points at Speakers that still exist, and a later correction of the same thing replaces the earlier one.
/// Re-Finalize carries these over to the new Speakers and Utterances.
public struct Corrections: Sendable, Equatable, Codable {
    /// A Speaker merged into another. The merged Speaker is kept whole, embedding included, so re-Finalize can
    /// recognize that voice again.
    public struct Merge: Sendable, Equatable, Codable {
        public let speaker: Speaker
        public internal(set) var into: Speaker.ID
    }

    /// The Utterance spanning `start...end` was moved to `speaker`.
    public struct Reassignment: Sendable, Equatable, Codable {
        public let start: TimeInterval
        public let end: TimeInterval
        public internal(set) var speaker: Speaker.ID
    }

    /// The Utterance spanning `start...end` had its text rewritten to `text`.
    public struct TextEdit: Sendable, Equatable, Codable {
        public let start: TimeInterval
        public let end: TimeInterval
        public let text: String
    }

    public internal(set) var merges: [Merge] = []
    public internal(set) var reassignments: [Reassignment] = []
    public internal(set) var textEdits: [TextEdit] = []

    public init() {}

    public var isEmpty: Bool { merges.isEmpty && reassignments.isEmpty && textEdits.isEmpty }
}

extension Transcript {
    /// Sets the **Speaker Label**. A blank label clears it, so the Speaker goes back to its generic name. The label is
    /// the user's own from now on, so the voice becomes a Known Voice again if it was forgotten; changing or clearing
    /// a suggested label rejects the suggestion. Saving an unchanged label of the user's changes nothing. Giving a
    /// label suggested for another Speaker rejects it there, so no two Speakers share it.
    public mutating func rename(speaker id: Speaker.ID, label: String) throws(CorrectionError) {
        let index = try speakerIndex(id)
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = label.isEmpty ? nil : label
        guard speakers[index].isLabelSuggested || speakers[index].label != new else { return }
        if speakers[index].isLabelSuggested, let suggested = speakers[index].label, suggested != new {
            speakers[index].rejectedLabels.append(suggested)
        }
        for other in speakers.indices where other != index && speakers[other].isLabelSuggested
            && speakers[other].label?.voiceKey == new?.voiceKey {
            try rejectSuggestedLabel(speaker: speakers[other].id)
        }
        speakers[index].label = new
        speakers[index].isLabelSuggested = false
        speakers[index].isVoiceForgotten = false
    }

    /// Keeps a suggested Speaker Label as the user's own. A Speaker without a suggestion is left as it is.
    public mutating func acceptSuggestedLabel(speaker id: Speaker.ID) throws(CorrectionError) {
        let index = try speakerIndex(id)
        speakers[index].isLabelSuggested = false
    }

    /// Clears a suggested Speaker Label and never suggests it for this Speaker again. A Speaker without a suggestion
    /// is left as it is.
    public mutating func rejectSuggestedLabel(speaker id: Speaker.ID) throws(CorrectionError) {
        let index = try speakerIndex(id)
        guard speakers[index].isLabelSuggested, let suggested = speakers[index].label else { return }
        speakers[index].rejectedLabels.append(suggested)
        speakers[index].label = nil
        speakers[index].isLabelSuggested = false
    }

    private func speakerIndex(_ id: Speaker.ID) throws(CorrectionError) -> Int {
        try requireFinalized()
        guard let index = speakers.firstIndex(where: { $0.id == id }) else { throw .unknownSpeaker(id) }
        return index
    }

    /// **Merge Speakers**: every Utterance of `merged` moves to `survivor`, which keeps its own label and embedding.
    /// The merged embedding is not averaged in: it stays in the merge record, where re-Finalize can still match it.
    /// Neighbouring Utterances that now share a Speaker stay separate, so their time ranges and words are untouched.
    public mutating func merge(_ merged: Speaker.ID, into survivor: Speaker.ID) throws(CorrectionError) {
        try requireFinalized()
        guard merged != survivor else { throw .sameSpeaker }
        guard let index = speakers.firstIndex(where: { $0.id == merged }) else { throw .unknownSpeaker(merged) }
        guard let kept = speaker(survivor) else { throw .unknownSpeaker(survivor) }
        guard speakers[index].role == .diarized, kept.role == .diarized else { throw .mergingMe }

        let removed = speakers.remove(at: index)
        for i in utterances.indices where utterances[i].speaker == merged {
            utterances[i].speaker = survivor
        }
        for i in corrections.merges.indices where corrections.merges[i].into == merged {
            corrections.merges[i].into = survivor
        }
        for i in corrections.reassignments.indices where corrections.reassignments[i].speaker == merged {
            corrections.reassignments[i].speaker = survivor
        }
        corrections.merges.append(.init(speaker: removed, into: survivor))
    }

    /// **Reassign**: moves one Utterance to another Speaker.
    public mutating func reassign(utterance index: Int, to speaker: Speaker.ID) throws(CorrectionError) {
        try requireFinalized()
        guard utterances.indices.contains(index) else { throw .unknownUtterance(index) }
        guard self.speaker(speaker) != nil else { throw .unknownSpeaker(speaker) }

        utterances[index].speaker = speaker
        let utterance = utterances[index]
        corrections.reassignments.removeAll { $0.start == utterance.start && $0.end == utterance.end }
        corrections.reassignments.append(.init(start: utterance.start, end: utterance.end, speaker: speaker))
    }

    /// Rewrites an Utterance's text. Its word timestamps no longer match the words, so they are dropped: the
    /// Utterance keeps its start and end, and playback seeks to the Utterance instead of to a word.
    public mutating func editText(utterance index: Int, text: String) throws(CorrectionError) {
        try requireFinalized()
        guard utterances.indices.contains(index) else { throw .unknownUtterance(index) }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw .emptyText }

        utterances[index].text = text
        utterances[index].words = []
        let utterance = utterances[index]
        corrections.textEdits.removeAll { $0.start == utterance.start && $0.end == utterance.end }
        corrections.textEdits.append(.init(start: utterance.start, end: utterance.end, text: text))
    }

    /// Whether the user rewrote this Utterance's text.
    public func hasEditedText(utterance index: Int) -> Bool {
        guard utterances.indices.contains(index) else { return false }
        let utterance = utterances[index]
        return corrections.textEdits.contains { $0.start == utterance.start && $0.end == utterance.end }
    }

    private func requireFinalized() throws(CorrectionError) {
        guard stage == .finalized else { throw .draft }
    }
}
