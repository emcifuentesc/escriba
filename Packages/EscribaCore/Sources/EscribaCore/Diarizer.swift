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

    /// How long each voice speaks.
    var spoken: [String: TimeInterval] {
        Dictionary(grouping: turns, by: \.speakerKey).mapValues { $0.reduce(0) { $0 + $1.end - $1.start } }
    }

    /// Merges voices until `count` are left, each time the two whose merge loses least (Ward's method): voices that
    /// sound alike, and short scraps before voices that speak a lot. A merged voice's embedding is the average of the
    /// two, weighted by how long each spoke.
    func merged(downTo count: Int) -> Diarization {
        var turns = turns
        var embeddings = embeddings
        var spoken = spoken
        func cost(_ a: String, _ b: String) -> Double {
            let (a, b, similarity) = (spoken[a]!, spoken[b]!, cosineSimilarity(embeddings[a] ?? [], embeddings[b] ?? []))
            return (1 - Double(similarity)) * a * b / max(a + b, .leastNormalMagnitude)
        }
        while spoken.count > max(count, 1) {
            let keys = spoken.keys.sorted()
            let pairs = keys.indices.flatMap { i in keys[(i + 1)...].map { (keys[i], $0) } }
            var (gone, kept) = pairs.min { cost($0.0, $0.1) < cost($1.0, $1.1) }!
            if spoken[gone]! > spoken[kept]! { swap(&gone, &kept) }
            let (goneTime, keptTime) = (spoken.removeValue(forKey: gone)!, spoken[kept]!)
            if let from = embeddings.removeValue(forKey: gone), let into = embeddings[kept], goneTime + keptTime > 0 {
                let share = Float(goneTime / (goneTime + keptTime))
                embeddings[kept] = zip(Self.unit(from), Self.unit(into)).map { $0 * share + $1 * (1 - share) }
            }
            spoken[kept] = goneTime + keptTime
            turns = turns.map { $0.speakerKey == gone ? Turn(speakerKey: kept, start: $0.start, end: $0.end) : $0 }
        }
        return Diarization(turns: turns, embeddings: embeddings)
    }

    private static func unit(_ vector: [Float]) -> [Float] {
        let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? vector.map { $0 / length } : vector
    }
}

/// The single seam over the diarization model.
public protocol Diarizer: Sendable {
    /// `samples` are one whole track, 16 kHz mono in [-1, 1). `speakerCount` is how many voices to look for, or nil to
    /// find out. `progress` gets the fraction done, from 0 to 1.
    func diarize(_ samples: [Float], speakerCount: Int?, progress: @escaping @Sendable (Double) -> Void) async throws -> Diarization
}
