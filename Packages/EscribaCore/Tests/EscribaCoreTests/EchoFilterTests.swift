import Foundation
import Testing
@testable import EscribaCore

/// Words are 0.3 s apart from `start`. The Source App is Speaker 2 and the microphone is Me, Speaker 1.
struct EchoFilterTests {
    static func said(_ text: String, at start: TimeInterval, by speaker: Speaker.ID) -> Utterance {
        let words = text.split(separator: " ").enumerated().map { index, word in
            TimedWord(text: String(word), start: start + 0.3 * Double(index), end: start + 0.3 * Double(index) + 0.25)
        }
        return Utterance(speaker: speaker, start: words.first!.start, end: words.last!.end, text: text, words: words)
    }

    static func sourceApp(_ text: String, at start: TimeInterval) -> Utterance { said(text, at: start, by: 2) }
    static func me(_ text: String, at start: TimeInterval) -> Utterance { said(text, at: start, by: 1) }

    static let system = [
        sourceApp("Thanks for joining. Let's review the plan for the spring campaign.", at: 0.3),
        sourceApp("Great. We need to decide whether to spend more on video or on radio.", at: 9.2),
    ]

    @Test func theSourceAppHeardALittleLaterIsEcho() {
        #expect(EchoFilter.isEcho(mic: Self.me("Thanks for joining. Let's review the plan for the spring campaign.", at: 0.35), system: Self.system))
        #expect(EchoFilter.isEcho(mic: Self.me("great we need to decide whether", at: 9.4), system: Self.system))
    }

    @Test func theSameWordsAtAnotherTimeAreMe() {
        #expect(!EchoFilter.isEcho(mic: Self.me("Let's review the plan for the spring campaign.", at: 5), system: Self.system))
    }

    @Test func speechOverTheSourceAppIsKept() {
        let overlapping = Self.me("Sorry, I have to step out for a minute.", at: 0.5)
        #expect(!EchoFilter.isEcho(mic: overlapping, system: Self.system))
        #expect(EchoFilter.removingEcho(from: [overlapping], system: Self.system) == [overlapping])
    }

    @Test func aWordMeSharesWithTheSourceAppStaysWithMe() {
        let mine = Self.me("I like the plan a lot", at: 2.6)
        #expect(EchoFilter.removingEcho(from: [mine], system: Self.system) == [mine])
    }

    @Test func echoInsideAnUtteranceIsCutOutOfIt() {
        let echoThenMe = Self.me("Great. We need to decide whether to spend more. Sure, I have the results.", at: 9.25)
        let kept = EchoFilter.removingEcho(from: [echoThenMe], system: Self.system)
        #expect(kept.map(\.text) == ["Sure, I have the results."])
        #expect(kept.first?.words.map(\.text) == ["Sure,", "I", "have", "the", "results."])
        #expect(kept.first?.start == echoThenMe.words[9].start)
        #expect(kept.first?.end == echoThenMe.end)

        let meThenEchoThenMe = Self.me("Yes. Thanks for joining. Let's review the plan. OK.", at: 0)
        #expect(EchoFilter.removingEcho(from: [meThenEchoThenMe], system: [Self.sourceApp("Thanks for joining. Let's review the plan.", at: 0.3)])
            .map(\.text) == ["Yes.", "OK."])
    }

    @Test func aWordTheTwoTracksHeardDifferentlyIsStillEcho() {
        #expect(EchoFilter.isEcho(mic: Self.me("Great. We need to decide weather to spend more", at: 9.2), system: Self.system))
    }

    @Test func aOneWordUtteranceTheSourceAppSaidIsEcho() {
        #expect(EchoFilter.isEcho(mic: Self.me("Great!", at: 9.3), system: Self.system))
    }

    @Test func wordsAreComparedWithoutCaseAccentsOrPunctuation() {
        let system = [Self.sourceApp("¿Qué tal el viaje a Valencia?", at: 1)]
        #expect(EchoFilter.isEcho(mic: Self.me("que tal, el viaje a valencia", at: 1.1), system: system))
    }

    @Test func withoutWordTimestampsTheWholeUtteranceIsComparedToTheSourceAppsAtTheSameTime() {
        func wordless(_ text: String, from start: TimeInterval, to end: TimeInterval, by speaker: Speaker.ID) -> Utterance {
            Utterance(speaker: speaker, start: start, end: end, text: text, words: [])
        }
        let system = [wordless("今日は 会議 の 資料 を 送ります", from: 2, to: 6, by: 2)]
        #expect(EchoFilter.isEcho(mic: wordless("今日は 会議 の 資料 を 送ります", from: 2.1, to: 6.1, by: 1), system: system))
        #expect(!EchoFilter.isEcho(mic: wordless("今日は 会議 の 資料 を 送ります", from: 20, to: 24, by: 1), system: system))
        #expect(!EchoFilter.isEcho(mic: wordless("ちょっと 待って ください", from: 3, to: 5, by: 1), system: system))
    }

    @Test func withoutTheSourceAppNothingIsEcho() {
        let mine = Self.me("Thanks for joining.", at: 0.3)
        #expect(EchoFilter.removingEcho(from: [mine], system: []) == [mine])
    }

    /// Headphones leaking: the words don't match the Source App's, but the microphone hardly heard them.
    @Test(arguments: [(-45, -20, true), (-27, -20, false), (-15, -20, false), (-45, -90, false)])
    func anUtteranceFarQuieterThanTheSourceAppIsFaintEcho(micLevel: Double, systemLevel: Double, isEcho: Bool) {
        func tone(_ level: Double) -> [Float] {
            [Float](repeating: Float(pow(10, level / 20)), count: Int(3 * AudioTrack.sampleRate))
        }
        let utterance = Utterance(speaker: 1, start: 1, end: 2, text: "lo estoy llamando", words: [])

        #expect(EchoFilter.isFaintEcho(utterance, mic: tone(micLevel), system: tone(systemLevel)) == isEcho)
    }

    @Test func speechAfterTheSourceAppTrackEndsIsNotFaintEcho() {
        let utterance = Utterance(speaker: 1, start: 5, end: 6, text: "adiós", words: [])

        #expect(!EchoFilter.isFaintEcho(utterance, mic: [Float](repeating: 0.001, count: 160_000), system: [0.5, 0.5]))
    }
}
