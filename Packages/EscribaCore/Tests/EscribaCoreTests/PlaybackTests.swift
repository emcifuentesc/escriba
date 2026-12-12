import Foundation
import Testing
@testable import EscribaCore

@Suite struct WordTimelineTests {
    static let utterances = [
        Utterance(speaker: 1, start: 0.5, end: 1.2, text: "Hola a todos.", words: [
            TimedWord(text: "Hola", start: 0.5, end: 0.7),
            TimedWord(text: "a", start: 0.75, end: 0.8),
            TimedWord(text: "todos.", start: 0.85, end: 1.2),
        ]),
        Utterance(speaker: 2, start: 3, end: 4, text: "Sin palabras", words: []),
        Utterance(speaker: 2, start: 5, end: 5.6, text: "Buenos días.", words: [
            TimedWord(text: "Buenos", start: 5, end: 5.3),
            TimedWord(text: "días.", start: 5.35, end: 5.6),
        ]),
    ]

    @Test(arguments: [
        (0.0, nil),
        (0.5, WordPosition(utterance: 0, word: 0)),
        (0.72, WordPosition(utterance: 0, word: 0)),
        (0.75, WordPosition(utterance: 0, word: 1)),
        (1.1, WordPosition(utterance: 0, word: 2)),
        (1.2, nil),
        (3.5, nil),
        (5.34, WordPosition(utterance: 2, word: 0)),
        (5.59, WordPosition(utterance: 2, word: 1)),
        (60.0, nil),
    ] as [(TimeInterval, WordPosition?)])
    func findsTheWordSpokenAtATime(time: TimeInterval, expected: WordPosition?) {
        #expect(WordTimeline(Self.utterances).word(at: time) == expected)
    }

    @Test func overlappingUtterancesPickTheLatestStartedWord() {
        let timeline = WordTimeline([
            Utterance(speaker: 1, start: 0, end: 2, text: "uno dos", words: [
                TimedWord(text: "uno", start: 0, end: 1), TimedWord(text: "dos", start: 1.5, end: 2),
            ]),
            Utterance(speaker: 2, start: 1.2, end: 1.4, text: "sí", words: [TimedWord(text: "sí", start: 1.2, end: 1.4)]),
        ])

        #expect(timeline.word(at: 1.3) == WordPosition(utterance: 1, word: 0))
        #expect(timeline.word(at: 1.6) == WordPosition(utterance: 0, word: 1))
    }

    @Test func anEmptyTranscriptHasNoCurrentWord() {
        #expect(WordTimeline([]).word(at: 1) == nil)
    }

    @Test func aTenThousandWordTranscriptFindsItsWordsFromStartToEnd() {
        let timeline = WordTimeline(Self.tenThousandWords)

        #expect(timeline.word(at: 0.1) == WordPosition(utterance: 0, word: 0))
        #expect(timeline.word(at: 1_000 * 0.35 + 0.1) == WordPosition(utterance: 50, word: 0))
        #expect(timeline.word(at: 9_999 * 0.35 + 0.1) == WordPosition(utterance: 499, word: 19))
    }

    @Test(.timedLocallyOnly) func aTenThousandWordTranscriptIsIndexedAndSearchedQuickly() {
        let clock = ContinuousClock()
        var timeline: WordTimeline!
        let built = clock.measure { timeline = WordTimeline(Self.tenThousandWords) }
        var found = 0
        let searched = clock.measure {
            for step in 0..<35_000 where timeline.word(at: Double(step) * 0.1) != nil { found += 1 }
        }

        #expect(found > 0)
        #expect(built < .milliseconds(100))
        #expect(searched < .milliseconds(100))
    }

    static let tenThousandWords = (0..<500).map { u in
        let words = (0..<20).map { w in
            let start = Double(u * 20 + w) * 0.35
            return TimedWord(text: "palabra", start: start, end: start + 0.3)
        }
        return Utterance(speaker: u % 3 + 1, start: words[0].start, end: words[19].end, text: "", words: words)
    }
}

@Suite struct SpeakerHueTests {
    @Test func aSpeakersHueDependsOnlyOnItsId() {
        #expect(Speaker(id: 3).hue == Speaker(id: 3, label: "Ana").hue)
    }

    @Test func theFirstEightSpeakersHaveDistinctHues() {
        let hues = (1...8).map { Speaker(id: $0).hue }
        for hue in hues { #expect((0..<1).contains(hue)) }
        for (i, a) in hues.enumerated() {
            for b in hues[(i + 1)...] {
                let distance = abs(a - b)
                #expect(min(distance, 1 - distance) > 0.08)
            }
        }
    }
}

@MainActor @Suite struct AudioSourceTests {
    let folder = URL.temporaryDirectory.appending(path: "EscribaCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    @Test func followsAMovedOriginalFileStoresAFreshBookmarkAndIsMissingOnceDeleted() throws {
        try FileManager.default.createDirectory(at: folder.appending(path: "moved"), withIntermediateDirectories: true)
        let original = folder.appending(path: "meeting.m4a")
        try Data("audio".utf8).write(to: original)
        let bookmark = try OriginalFile.bookmark(original)
        let library = try Library(storeURL: folder.appending(path: "Library.store"))
        let transcript = Transcript(title: "Meeting", language: .spanish, originalFileBookmark: bookmark)
        try library.save(transcript)

        #expect(try playable(library.audioSource(for: transcript.id)) == original.resolvingSymlinksInPath())
        #expect(try library.transcripts().first?.originalFileBookmark == bookmark)

        let moved = folder.appending(path: "moved/renamed meeting.m4a")
        try FileManager.default.moveItem(at: original, to: moved)
        #expect(OriginalFile.resolve(bookmark)?.refreshedBookmark != nil)

        #expect(try playable(library.audioSource(for: transcript.id)) == moved.resolvingSymlinksInPath())
        let stored = try #require(try library.transcripts().first?.originalFileBookmark)
        #expect(stored != bookmark)
        #expect(OriginalFile.resolve(stored)?.refreshedBookmark == nil)

        try FileManager.default.removeItem(at: moved)
        #expect(try library.audioSource(for: transcript.id) == .missing)
    }

    private func playable(_ source: AudioSource) -> URL? {
        guard case .available(let url) = source else { return nil }
        return url.resolvingSymlinksInPath()
    }

    @Test func anOriginalFileInTheTrashIsMissingUntilItIsPutBack() throws {
        let trash = folder.appending(path: ".Trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let original = folder.appending(path: "meeting.m4a")
        try Data("audio".utf8).write(to: original)
        let bookmark = try OriginalFile.bookmark(original)

        try FileManager.default.moveItem(at: original, to: trash.appending(path: "meeting.m4a"))
        #expect(OriginalFile.resolve(bookmark) == nil)

        try FileManager.default.moveItem(at: trash.appending(path: "meeting.m4a"), to: original)
        #expect(OriginalFile.resolve(bookmark)?.url.resolvingSymlinksInPath() == original.resolvingSymlinksInPath())
    }

    @Test func aTranscriptWithoutAnOriginalFileHasNoAudio() throws {
        let library = try Library(storeURL: folder.appending(path: "Library.store"))
        let transcript = Transcript(title: "Untitled", language: .english)
        try library.save(transcript)

        #expect(try library.audioSource(for: transcript.id) == .missing)
        #expect(try library.audioSource(for: UUID()) == .missing)
    }
}
