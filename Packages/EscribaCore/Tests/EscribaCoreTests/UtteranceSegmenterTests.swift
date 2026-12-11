import Testing
@testable import EscribaCore

/// Frames of 0.1 s (1600 samples) unless a test says otherwise. Defaults: pause 0.5 s, minimum 0.25 s, padding 0.2 s.
struct UtteranceSegmenterTests {
    typealias Frame = UtteranceSegmenter.Frame
    typealias Boundary = UtteranceSegmenter.Boundary

    static func speech(_ count: Int, length: Int = 1600, loudness: Float = 0.3) -> [Frame] {
        Array(repeating: Frame(probability: 0.9, loudness: loudness, sampleCount: length), count: count)
    }

    static func silence(_ count: Int, length: Int = 1600) -> [Frame] {
        Array(repeating: Frame(probability: 0.1, loudness: 0.001, sampleCount: length), count: count)
    }

    /// Each Boundary with the index of the frame that produced it.
    static func feed(_ frames: [Frame], to segmenter: inout UtteranceSegmenter) -> [(frame: Int, boundary: Boundary)] {
        frames.enumerated().compactMap { index, frame in segmenter.handle(frame).map { (index, $0) } }
    }

    @Test func aPauseAsLongAsTheThresholdEndsTheUtterance() {
        var segmenter = UtteranceSegmenter()
        let ended = Self.feed(Self.speech(10) + Self.silence(6), to: &segmenter)
        #expect(ended.map(\.frame) == [14])
        #expect(ended.map(\.boundary) == [Boundary(range: 0..<19_200, speechEnd: 16_000)])
    }

    @Test func aDipShorterThanThePauseContinuesTheUtterance() {
        var segmenter = UtteranceSegmenter()
        let ended = Self.feed(Self.speech(5) + Self.silence(4) + Self.speech(5) + Self.silence(5), to: &segmenter)
        #expect(ended.map(\.boundary) == [Boundary(range: 0..<25_600, speechEnd: 22_400)])
    }

    @Test func speechShorterThanTheMinimumIsDropped() {
        var segmenter = UtteranceSegmenter()
        #expect(Self.feed(Self.speech(2) + Self.silence(10), to: &segmenter).isEmpty)
        #expect(Self.feed(Self.speech(3) + Self.silence(5), to: &segmenter).map(\.boundary.speechEnd) == [24_000])
    }

    @Test func speechAtTheMaximumIsCutAtTheQuietestRecentFrame() {
        var segmenter = UtteranceSegmenter(configuration: .init(maxUtteranceSeconds: 2, cutSearchSeconds: 1))
        var frames = Self.speech(25)
        frames[5].loudness = 0.001
        frames[13].loudness = 0.01
        frames[14].loudness = 0.02
        let ended = Self.feed(frames + Self.silence(5), to: &segmenter)
        #expect(ended.map(\.frame) == [19, 29])
        #expect(ended.map(\.boundary) == [
            Boundary(range: 0..<21_600, speechEnd: 21_600),
            Boundary(range: 21_600..<43_200, speechEnd: 40_000),
        ])
    }

    @Test func paddingStopsAtWhatWasHeardAndAtThePreviousUtterance() {
        var segmenter = UtteranceSegmenter(configuration: .init(pauseSeconds: 0.1))
        let ended = Self.feed(Self.silence(1) + Self.speech(5) + Self.silence(1) + Self.speech(5) + Self.silence(1), to: &segmenter)
        #expect(ended.map(\.boundary) == [
            Boundary(range: 0..<11_200, speechEnd: 9_600),
            Boundary(range: 11_200..<20_800, speechEnd: 19_200),
        ])
    }

    @Test func aFrameThatCrossesThePauseThresholdEndsTheUtterance() {
        var segmenter = UtteranceSegmenter()
        let ended = Self.feed(Self.speech(10, length: 1_000) + Self.silence(3, length: 3_000), to: &segmenter)
        #expect(ended.map(\.frame) == [12])
        #expect(ended.map(\.boundary) == [Boundary(range: 0..<13_200, speechEnd: 10_000)])
    }

    @Test func aPauseEndsTheUtteranceWithItsPartialFrameAndJumpsToTheResumePoint() {
        var segmenter = UtteranceSegmenter()
        _ = Self.feed(Self.silence(3) + Self.speech(6) + Self.speech(1, length: 500), to: &segmenter)
        #expect(segmenter.pause(resumingAt: 20_000) == Boundary(range: 1_600..<14_900, speechEnd: 14_900))
        #expect(segmenter.position == 20_000)
        #expect(segmenter.earliestRetained == 20_000)

        let ended = Self.feed(Self.speech(5) + Self.silence(5), to: &segmenter)
        #expect(ended.map(\.boundary) == [Boundary(range: 20_000..<31_200, speechEnd: 28_000)])
    }

    @Test func aPauseWithoutEnoughSpeechEndsNothing() {
        var segmenter = UtteranceSegmenter()
        _ = Self.feed(Self.silence(3) + Self.speech(2), to: &segmenter)
        #expect(segmenter.pause(resumingAt: 8_000) == nil)
        #expect(segmenter.pause(resumingAt: 9_000) == nil)
    }

    @Test func earlierAudioIsReleasedOnceNoUtteranceCanReachIt() {
        var segmenter = UtteranceSegmenter()
        _ = Self.feed(Self.silence(10), to: &segmenter)
        #expect(segmenter.earliestRetained == 16_000 - 3_200)
        _ = Self.feed(Self.speech(20), to: &segmenter)
        #expect(segmenter.earliestRetained == 16_000 - 3_200)
        _ = Self.feed(Self.silence(5), to: &segmenter)
        #expect(segmenter.earliestRetained == 56_000 - 3_200)
    }
}
