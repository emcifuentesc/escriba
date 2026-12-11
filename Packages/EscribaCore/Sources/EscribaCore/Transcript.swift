import Foundation

/// The time-stamped text produced from a **File Transcription** or a **Live Session**.
public struct Transcript: Sendable, Equatable, Identifiable, Codable {
    public let id: UUID
    public var title: String
    public let createdAt: Date
    /// A Transcript has exactly one language, chosen when it starts.
    public let language: Language
    public var speakers: [Speaker]
    /// Ordered by start time.
    public var utterances: [Utterance]
    /// Bookmark to the **Original File** of a File Transcription; the Library never copies it.
    public let originalFileBookmark: Data?
    /// The recorded tracks of a Live Session, kept in the Library. Empty for a File Transcription.
    public let libraryTracks: [LibraryTrack]

    public init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = .now,
        language: Language,
        speakers: [Speaker] = [],
        utterances: [Utterance] = [],
        originalFileBookmark: Data? = nil,
        libraryTracks: [LibraryTrack] = []
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.language = language
        self.speakers = speakers
        self.utterances = utterances
        self.originalFileBookmark = originalFileBookmark
        self.libraryTracks = libraryTracks
    }

    public var duration: TimeInterval { utterances.last?.end ?? 0 }

    public func speaker(_ id: Speaker.ID) -> Speaker? { speakers.first { $0.id == id } }
}

/// One distinct voice within a single Transcript.
public struct Speaker: Sendable, Equatable, Identifiable, Codable {
    /// 1-based, as shown in the generic name.
    public let id: Int
    /// The **Speaker Label** the user gave this Speaker, if any.
    public var label: String?
    /// The voice embedding diarization measured for this Speaker, kept for recognizing them across Transcripts later.
    /// Nil when diarization heard no voice.
    public let embedding: [Float]?

    public init(id: Int, label: String? = nil, embedding: [Float]? = nil) {
        self.id = id
        self.label = label
        self.embedding = embedding
    }

    /// The **Speaker Label** Finalize gives the microphone track of a Live Session.
    public static let meLabel = "Me"

    public var name: String { label ?? "Speaker \(id)" }
}

/// A continuous stretch of speech from one Speaker, bounded by pauses and by changes of Speaker.
public struct Utterance: Sendable, Equatable, Codable {
    public var speaker: Speaker.ID
    /// Seconds from the start of the recording.
    public let start: TimeInterval
    public let end: TimeInterval
    public var text: String
    /// Empty for languages without word timestamps.
    public let words: [TimedWord]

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
