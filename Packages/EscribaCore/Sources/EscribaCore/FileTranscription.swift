import Foundation

/// A File Transcription: decode the Original File, Finalize it, and return the Transcript to keep in the Library.
public struct FileTranscription: Sendable {
    private let finalizer: Finalizer

    public init(transcriber: any Transcriber, diarizer: any Diarizer) {
        finalizer = Finalizer(transcriber: transcriber, diarizer: diarizer)
    }

    /// `progress` covers the Finalize pass, from 0 to 1; decoding comes first and is quick.
    @concurrent
    public func run(
        _ url: URL,
        language: Language = .auto,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> Transcript {
        let track = try await AudioDecoder.decode(url)
        let prior = Transcript(
            title: url.deletingPathExtension().lastPathComponent,
            language: language,
            originalFileBookmark: try OriginalFile.bookmark(url)
        )
        return try await finalizer.finalize(tracks: [track], language: language, prior: prior, progress: progress)
    }
}
