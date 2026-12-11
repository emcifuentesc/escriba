import Foundation

/// Who spoke when in one track, as the diarizer sees it.
public struct Diarization: Sendable, Equatable {
    /// One stretch of one voice. Turns of different voices may overlap where people talk at once.
    public struct Turn: Sendable, Equatable {
        /// The diarizer's own name for the voice, meaningful only within this Diarization.
        public let speakerKey: String
        /// Seconds from the start of the track.
        public let start: TimeInterval
        public let end: TimeInterval

        public init(speakerKey: String, start: TimeInterval, end: TimeInterval) {
            self.speakerKey = speakerKey
            self.start = start
            self.end = end
        }
    }

    public let turns: [Turn]
    /// One voice embedding per speaker key.
    public let embeddings: [String: [Float]]

    public init(turns: [Turn], embeddings: [String: [Float]]) {
        self.turns = turns
        self.embeddings = embeddings
    }
}

/// The single seam over the diarization model.
public protocol Diarizer: Sendable {
    /// `samples` are one whole track, 16 kHz mono in [-1, 1). `progress` gets the fraction done, from 0 to 1.
    func diarize(_ samples: [Float], progress: @escaping @Sendable (Double) -> Void) async throws -> Diarization
}
