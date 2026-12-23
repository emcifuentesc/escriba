import Foundation

/// A File Transcription: decode the Original File, Finalize it, and return the Transcript to keep in the Library.
public struct FileTranscription: Sendable {
    private let finalizer: Finalizer

    public init(transcriber: any Transcriber, diarizer: any Diarizer) {
        finalizer = Finalizer(transcriber: transcriber, diarizer: diarizer)
    }

    /// `progress` gets 0 once decoding is done, then the fraction of the Finalize pass done, up to 1. `checkpoint`
    /// is the Finalize pass's, awaited before each chunk.
    @concurrent
    public func run(
        _ url: URL,
        language: Language = .auto,
        speakerCount: Int? = nil,
        progress: @escaping @Sendable (Double) -> Void = { _ in },
        checkpoint: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> Transcript {
        let track = try await AudioDecoder.decode(url)
        progress(0)
        let prior = Transcript(
            title: url.deletingPathExtension().lastPathComponent,
            language: language,
            originalFileBookmark: try OriginalFile.bookmark(url),
            speakerCount: speakerCount
        )
        return try await finalizer.finalize(tracks: [track], language: language, prior: prior, progress: progress, checkpoint: checkpoint)
    }
}
