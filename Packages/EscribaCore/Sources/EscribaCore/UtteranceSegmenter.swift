/// Cuts one Live Session track into **Utterances** as it is heard: voice activity frames in, Utterance boundaries out.
/// Positions are sample indices on the track's timeline (16 kHz), the same timeline as its stored file.
public struct UtteranceSegmenter: Sendable {
    public struct Configuration: Sendable, Equatable {
        /// The speech probability at or above which a frame counts as speech.
        public var speechThreshold: Float
        /// How long the speech must stop for its Utterance to end.
        public var pauseSeconds: Double
        /// Shorter speech is dropped: a cough or a click, not an Utterance.
        public var minUtteranceSeconds: Double
        /// Longer speech is cut, so a speaker who never pauses still shows up in the Draft Transcript.
        public var maxUtteranceSeconds: Double
        /// How far back from the maximum length to look for the quietest frame to cut at.
        public var cutSearchSeconds: Double
        /// Audio kept on each side of the speech, so its first and last sounds aren't clipped.
        public var paddingSeconds: Double

        public init(
            speechThreshold: Float = 0.5,
            pauseSeconds: Double = 0.5,
            minUtteranceSeconds: Double = 0.25,
            maxUtteranceSeconds: Double = 20,
            cutSearchSeconds: Double = 5,
            paddingSeconds: Double = 0.2
        ) {
            self.speechThreshold = speechThreshold
            self.pauseSeconds = pauseSeconds
            self.minUtteranceSeconds = minUtteranceSeconds
            self.maxUtteranceSeconds = maxUtteranceSeconds
            self.cutSearchSeconds = cutSearchSeconds
            self.paddingSeconds = paddingSeconds
        }
    }

    /// One frame of the track, in order.
    public struct Frame: Sendable, Equatable {
        public var probability: Float
        /// RMS, to find the quietest place to cut an Utterance that reached the maximum length.
        public var loudness: Float
        /// A full frame, or fewer samples for the last frame before a pause or Stop.
        public var sampleCount: Int

        public init(probability: Float, loudness: Float, sampleCount: Int) {
            self.probability = probability
            self.loudness = loudness
            self.sampleCount = sampleCount
        }
    }

    /// An Utterance that ended.
    public struct Boundary: Sendable, Equatable {
        /// The samples to transcribe: the speech with its padding.
        public var range: Range<Int>
        /// Where the speech itself ended, before padding.
        public var speechEnd: Int
    }

    private struct Heard {
        let range: Range<Int>
        let loudness: Float
    }

    private enum State {
        case silent
        /// `recent` holds the frames since `start` within the cut search window.
        case speaking(start: Int, lastSpeechEnd: Int, recent: [Heard])
    }

    public let configuration: Configuration
    private let pause: Int
    private let minLength: Int
    private let maxLength: Int
    private let cutSearch: Int
    private let padding: Int

    private var state = State.silent
    /// Everything up to here has been heard.
    public private(set) var position = 0
    /// The previous cut or resume point, which no later Utterance reaches back past.
    private var floor = 0

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        func samples(_ seconds: Double) -> Int { Int((seconds * AudioTrack.sampleRate).rounded()) }
        pause = samples(configuration.pauseSeconds)
        minLength = samples(configuration.minUtteranceSeconds)
        maxLength = samples(configuration.maxUtteranceSeconds)
        cutSearch = samples(configuration.cutSearchSeconds)
        padding = samples(configuration.paddingSeconds)
    }

    /// The first sample a future Boundary may include; older audio can be dropped.
    public var earliestRetained: Int {
        switch state {
        case .silent: max(floor, position - padding)
        case .speaking(let start, _, _): max(floor, start - padding)
        }
    }

    /// Takes the next frame. Returns the Utterance it ended, if any: at a long enough pause, or a cut at the quietest
    /// recent frame once the speech reaches the maximum length.
    public mutating func handle(_ frame: Frame) -> Boundary? {
        let heard = Heard(range: position..<position + frame.sampleCount, loudness: frame.loudness)
        position = heard.range.upperBound
        let isSpeech = frame.probability >= configuration.speechThreshold

        guard case .speaking(let start, var lastSpeechEnd, var recent) = state else {
            if isSpeech { state = .speaking(start: heard.range.lowerBound, lastSpeechEnd: position, recent: [heard]) }
            return nil
        }
        if isSpeech { lastSpeechEnd = position }
        recent.append(heard)
        recent.removeAll { $0.range.lowerBound < position - cutSearch }

        if position - lastSpeechEnd >= pause {
            return endSpeech(start: start, end: lastSpeechEnd)
        }
        guard position - start >= maxLength, let quietest = recent.min(by: { $0.loudness < $1.loudness }) else {
            state = .speaking(start: start, lastSpeechEnd: lastSpeechEnd, recent: recent)
            return nil
        }
        let cut = (quietest.range.lowerBound + quietest.range.upperBound) / 2
        let boundary = Boundary(range: max(floor, start - padding)..<cut, speechEnd: cut)
        floor = cut
        state = .speaking(start: cut, lastSpeechEnd: max(lastSpeechEnd, cut), recent: recent.filter { $0.range.upperBound > cut })
        return boundary
    }

    /// Ends the speech in progress, since an Utterance never spans a pause (ADR 0005), and continues at `resumingAt`,
    /// where the track resumes after its padding to the longer track. At Stop, ends the track.
    public mutating func pause(resumingAt resume: Int) -> Boundary? {
        precondition(resume >= position)
        var boundary: Boundary?
        if case .speaking(let start, let lastSpeechEnd, _) = state {
            boundary = endSpeech(start: start, end: lastSpeechEnd)
        }
        state = .silent
        position = resume
        floor = resume
        return boundary
    }

    private mutating func endSpeech(start: Int, end: Int) -> Boundary? {
        state = .silent
        guard end - start >= minLength else { return nil }
        let range = max(floor, start - padding)..<min(position, end + padding)
        floor = range.upperBound
        return Boundary(range: range, speechEnd: end)
    }
}
