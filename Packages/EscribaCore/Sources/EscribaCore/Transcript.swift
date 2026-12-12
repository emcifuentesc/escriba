import Foundation

/// The time-stamped text produced from a **File Transcription** or a **Live Session**.
/// Speakers and Utterances change only through Finalize and the corrections in `Corrections.swift`, so every user
/// correction lands in `corrections`.
public struct Transcript: Sendable, Equatable, Identifiable, Codable {
    /// A **Draft Transcript** has temporary Speakers; Finalize settles them, and only then can the user correct them.
    public enum Stage: String, Sendable, Codable {
        case draft
        case finalized
    }

    public let id: UUID
    public var title: String
    public let createdAt: Date
    /// A Transcript has exactly one language, chosen when it starts.
    public let language: Language
    public let stage: Stage
    public internal(set) var speakers: [Speaker]
    /// Ordered by start time.
    public internal(set) var utterances: [Utterance]
    /// What the user corrected by hand, so re-Finalize can carry it over. Speaker Labels live on the Speakers.
    public internal(set) var corrections: Corrections
    /// Bookmark to the **Original File** of a File Transcription; the Library never copies it.
    public let originalFileBookmark: Data?
    /// The recorded tracks of a Live Session, kept in the Library. Empty for a File Transcription.
    public let libraryTracks: [LibraryTrack]
    /// Nil until the user summarizes the Transcript. Re-Finalize keeps it.
    public var summary: Summary?

    public init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = .now,
        language: Language,
        stage: Stage = .draft,
        speakers: [Speaker] = [],
        utterances: [Utterance] = [],
        corrections: Corrections = Corrections(),
        originalFileBookmark: Data? = nil,
        libraryTracks: [LibraryTrack] = [],
        summary: Summary? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.language = language
        self.stage = stage
        self.speakers = speakers
        self.utterances = utterances
        self.corrections = corrections
        self.originalFileBookmark = originalFileBookmark
        self.libraryTracks = libraryTracks
        self.summary = summary
    }

    public var duration: TimeInterval { utterances.last?.end ?? 0 }

    public func speaker(_ id: Speaker.ID) -> Speaker? { speakers.first { $0.id == id } }

    /// Adds an Utterance to a Draft Transcript in start order, adding its temporary Speaker on first use.
    mutating func insertDraft(_ utterance: Utterance, by speaker: Speaker) {
        precondition(stage == .draft && utterance.speaker == speaker.id)
        if self.speaker(speaker.id) == nil { speakers.append(speaker) }
        utterances.insert(utterance, at: utterances.firstIndex { $0.start > utterance.start } ?? utterances.endIndex)
    }

    /// Replaces every Utterance of `speaker` in a Draft Transcript, keeping start order.
    mutating func replaceDraftUtterances(of speaker: Speaker, with replacement: [Utterance]) {
        utterances.removeAll { $0.speaker == speaker.id }
        for utterance in replacement { insertDraft(utterance, by: speaker) }
    }
}

/// One distinct voice within a single Transcript.
public struct Speaker: Sendable, Equatable, Identifiable, Codable {
    /// 1-based, as shown in the generic name.
    public let id: Int
    /// The **Speaker Label** the user gave this Speaker, if any.
    public internal(set) var label: String?
    /// The voice embedding diarization measured for this Speaker, kept for recognizing them across Transcripts later
    /// and for finding them again on re-Finalize. Nil when diarization heard no voice.
    public let embedding: [Float]?
    /// `.me` for **Me**, the Speaker of a Live Session's microphone track, which diarization never finds. A Speaker
    /// Label renames Me without making it any less Me.
    public let role: AudioTrack.Role

    public init(id: Int, label: String? = nil, embedding: [Float]? = nil, role: AudioTrack.Role = .diarized) {
        self.id = id
        self.label = label
        self.embedding = embedding
        self.role = role
    }

    public var name: String {
        label ?? (role == .me ? "Me" : "Speaker \(id)")
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, embedding, role
    }

    /// Speakers stored before roles existed are diarized; `Library` turns the old "Me" label back into the role.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        label = try container.decodeIfPresent(String.self, forKey: .label)
        embedding = try container.decodeIfPresent([Float].self, forKey: .embedding)
        role = try container.decodeIfPresent(AudioTrack.Role.self, forKey: .role) ?? .diarized
    }
}

/// A continuous stretch of speech from one Speaker, bounded by pauses and by changes of Speaker.
public struct Utterance: Sendable, Equatable, Codable {
    public internal(set) var speaker: Speaker.ID
    /// Seconds from the start of the recording.
    public let start: TimeInterval
    public let end: TimeInterval
    public internal(set) var text: String
    /// Empty for languages without word timestamps, and once the user edits the text.
    public internal(set) var words: [TimedWord]

    public init(speaker: Speaker.ID, start: TimeInterval, end: TimeInterval, text: String, words: [TimedWord]) {
        self.speaker = speaker
        self.start = start
        self.end = end
        self.text = text
        self.words = words
    }
}

/// One track of a Live Session, stored in the Library's folder for its Transcript (`Library.folder(for:)`).
public struct LibraryTrack: Sendable, Equatable, Codable {
    public let role: AudioTrack.Role
    public let fileName: String

    public init(role: AudioTrack.Role, fileName: String) {
        self.role = role
        self.fileName = fileName
    }
}
