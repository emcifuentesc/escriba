import Foundation
import SwiftData

/// The collection of all Transcripts, kept in SwiftData under Application Support (ADR 0003).
/// SwiftData stays inside this type: callers only see `Transcript` values.
@MainActor
public final class Library {
    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }

    public init(storeURL: URL) throws {
        try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        container = try ModelContainer(for: TranscriptRecord.self, configurations: ModelConfiguration(url: storeURL))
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

    public func delete(_ id: Transcript.ID) throws {
        guard let record = try record(id) else { return }
        context.delete(record)
        try context.save()
    }

    /// Follows the Original File's bookmark, and stores a fresh one when the file has moved or been renamed.
    /// Live Session tracks kept in the Library will resolve here too, once they exist.
    public func audioSource(for id: Transcript.ID) throws -> AudioSource {
        guard let record = try record(id), let bookmark = record.originalFileBookmark,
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
    /// Speakers and Utterances as JSON: they are always read and written whole, with the Transcript.
    var content: Data

    init(_ transcript: Transcript) throws {
        id = transcript.id
        title = transcript.title
        createdAt = transcript.createdAt
        language = transcript.language.rawValue
        originalFileBookmark = transcript.originalFileBookmark
        content = try JSONEncoder().encode(Content(speakers: transcript.speakers, utterances: transcript.utterances))
    }

    func update(from transcript: Transcript) throws {
        title = transcript.title
        content = try JSONEncoder().encode(Content(speakers: transcript.speakers, utterances: transcript.utterances))
    }

    func transcript() throws -> Transcript {
        guard let language = Language(rawValue: language) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unknown language \(self.language)"))
        }
        let content = try JSONDecoder().decode(Content.self, from: content)
        return Transcript(
            id: id,
            title: title,
            createdAt: createdAt,
            language: language,
            speakers: content.speakers,
            utterances: content.utterances,
            originalFileBookmark: originalFileBookmark
        )
    }

    private struct Content: Codable {
        let speakers: [Speaker]
        let utterances: [Utterance]
    }
}
