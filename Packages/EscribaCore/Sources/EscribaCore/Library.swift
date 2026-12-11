import Foundation
import SwiftData

/// The collection of all Transcripts, kept in SwiftData under Application Support (ADR 0003), with each Live Session's
/// audio in a folder of its own next to the store. SwiftData stays inside this type: callers only see `Transcript` values.
@MainActor
public final class Library {
    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }
    private nonisolated let liveSessionsDirectory: URL

    public init(storeURL: URL) throws {
        try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        container = try ModelContainer(for: TranscriptRecord.self, configurations: ModelConfiguration(url: storeURL))
        liveSessionsDirectory = storeURL.deletingLastPathComponent().appending(path: "Live Sessions", directoryHint: .isDirectory)
    }

    /// Where a Live Session's tracks are written while it records, and kept afterwards.
    public nonisolated func folder(for id: Transcript.ID) -> URL {
        liveSessionsDirectory.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    /// A Live Session's tracks mixed into one, for playback.
    public nonisolated static let liveSessionMixFileName = "Mix.caf"

    public nonisolated func url(of track: LibraryTrack, in transcript: Transcript) -> URL {
        folder(for: transcript.id).appending(path: track.fileName)
    }

    public static var defaultStoreURL: URL {
        URL.applicationSupportDirectory.appending(path: "Escriba/Library.store")
    }

    /// Newest first.
    public func transcripts() throws -> [Transcript] {
        let records = try context.fetch(FetchDescriptor<TranscriptRecord>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))
        return try records.map { try $0.transcript() }
    }

    /// Inserts the Transcript, or replaces the stored one with the same id.
    public func save(_ transcript: Transcript) throws {
        if let record = try record(transcript.id) {
            try record.update(from: transcript)
        } else {
            context.insert(try TranscriptRecord(transcript))
        }
        try context.save()
    }

    /// Gives the Transcript a new title, trimmed, and returns it. A blank title, or a Transcript the Library doesn't
    /// hold, changes nothing and returns nil.
    @discardableResult
    public func rename(_ id: Transcript.ID, to title: String) throws -> String? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let record = try record(id) else { return nil }
        record.title = title
        try context.save()
        return title
    }

    /// Removes the Transcript and the Live Session audio kept for it in the Library. An Original File is never touched.
    /// Deleting again, or after the audio folder is already gone, succeeds.
    public func delete(_ id: Transcript.ID) throws {
        if let record = try record(id) {
            context.delete(record)
            try context.save()
        }
        do {
            try FileManager.default.removeItem(at: folder(for: id))
        } catch CocoaError.fileNoSuchFile {}
    }

    /// A Live Session plays its mix of all tracks, written by Finalize, or the Source App track if Finalize never
    /// wrote one. A File Transcription follows the Original File's bookmark, and stores a fresh one when the file has
    /// moved or been renamed.
    public func audioSource(for id: Transcript.ID) throws -> AudioSource {
        guard let record = try record(id) else { return .missing }
        if let tracks = try record.decodedLibraryTracks(), !tracks.isEmpty {
            let folder = folder(for: id)
            let candidates = [Self.liveSessionMixFileName] + tracks.filter { $0.role == .diarized }.map(\.fileName)
            return candidates.map { folder.appending(path: $0) }
                .first { FileManager.default.fileExists(atPath: $0.path) }
                .map(AudioSource.available) ?? .missing
        }
        guard let bookmark = record.originalFileBookmark,
              let original = OriginalFile.resolve(bookmark) else { return .missing }
        if let refreshed = original.refreshedBookmark {
            record.originalFileBookmark = refreshed
            try context.save()
        }
        return .available(original.url)
    }

    private func record(_ id: UUID) throws -> TranscriptRecord? {
        var descriptor = FetchDescriptor<TranscriptRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}

@Model
final class TranscriptRecord {
    @Attribute(.unique) var id: UUID
    var title: String
    var createdAt: Date
    var language: String
    var originalFileBookmark: Data?
    /// `[LibraryTrack]` as JSON. Nil for File Transcriptions, and for records stored before Live Sessions existed.
    var libraryTracks: Data?
    /// Stage, Speakers, Utterances and corrections as JSON: they are always read and written whole, with the Transcript.
    var content: Data

    init(_ transcript: Transcript) throws {
        id = transcript.id
        title = transcript.title
        createdAt = transcript.createdAt
        language = transcript.language.rawValue
        originalFileBookmark = transcript.originalFileBookmark
        libraryTracks = transcript.libraryTracks.isEmpty ? nil : try JSONEncoder().encode(transcript.libraryTracks)
        content = try JSONEncoder().encode(Content(transcript))
    }

    /// Re-Finalize may change the language as well as the content.
    func update(from transcript: Transcript) throws {
        title = transcript.title
        language = transcript.language.rawValue
        content = try JSONEncoder().encode(Content(transcript))
    }

    func transcript() throws -> Transcript {
        guard let language = Language(rawValue: language) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unknown language \(self.language)"))
        }
        let content = try JSONDecoder().decode(Content.self, from: content)
        let tracks = try decodedLibraryTracks() ?? []
        let isLegacy = content.stage == nil
        // Before stages, only a Live Session kept ahead of its Finalize had no Speakers and no Utterances.
        let isUnfinalizedSession = !tracks.isEmpty && content.speakers.isEmpty && content.utterances.isEmpty
        return Transcript(
            id: id,
            title: title,
            createdAt: createdAt,
            language: language,
            stage: content.stage ?? (isUnfinalizedSession ? .draft : .finalized),
            speakers: isLegacy ? Self.restoringMe(in: content.speakers, tracks: tracks) : content.speakers,
            utterances: content.utterances,
            corrections: content.corrections,
            originalFileBookmark: originalFileBookmark,
            libraryTracks: tracks
        )
    }

    /// Before Speakers had roles, Finalize marked the microphone track's Speaker with the label "Me" and no embedding.
    private static func restoringMe(in speakers: [Speaker], tracks: [LibraryTrack]) -> [Speaker] {
        guard tracks.contains(where: { $0.role == .me }) else { return speakers }
        return speakers.map { speaker in
            guard speaker.label == "Me", speaker.embedding == nil else { return speaker }
            return Speaker(id: speaker.id, role: .me)
        }
    }

    func decodedLibraryTracks() throws -> [LibraryTrack]? {
        try libraryTracks.map { try JSONDecoder().decode([LibraryTrack].self, from: $0) }
    }

    private struct Content: Codable {
        /// Nil for records stored before stages, Speaker roles and corrections existed.
        let stage: Transcript.Stage?
        let speakers: [Speaker]
        let utterances: [Utterance]
        let corrections: Corrections

        init(_ transcript: Transcript) {
            stage = transcript.stage
            speakers = transcript.speakers
            utterances = transcript.utterances
            corrections = transcript.corrections
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            stage = try container.decodeIfPresent(Transcript.Stage.self, forKey: .stage)
            speakers = try container.decode([Speaker].self, forKey: .speakers)
            utterances = try container.decode([Utterance].self, forKey: .utterances)
            corrections = try container.decodeIfPresent(Corrections.self, forKey: .corrections) ?? Corrections()
        }
    }
}
