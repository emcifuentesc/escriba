import AppKit
import AVFoundation
import Observation
import Synchronization
import Testing
@testable import EscribaCore

@MainActor
struct DictationRunnerTests {
    private let capture = FakeCapture()
    private let inserter = RecordingInserter()
    private let indicator = FakeIndicator()
    private let transcriber = FakeTranscriber(text: "Hello there.")
    private let clock = ManualClock()

    private func runner(
        transcriber: (any Transcriber)? = nil,
        language: Language = .english,
        activity: InteractiveActivity? = nil
    ) -> DictationRunner {
        let model = transcriber ?? self.transcriber
        return DictationRunner(
            capture: capture,
            inserter: inserter,
            indicator: indicator,
            transcriber: { model },
            activeLanguage: { language },
            now: { [clock] in clock.now },
            activity: activity
        )
    }

    /// Presses and releases the hotkey `held` apart.
    private func press(_ runner: DictationRunner, for held: Duration = .seconds(1)) {
        runner.handle(.hotkeyDown)
        clock.advance(held)
        runner.handle(.hotkeyUp)
    }

    @Test func dictationClaimsTheActivityFromPressUntilInsertion() async {
        let activity = InteractiveActivity()
        activity.claim(.liveSession)
        let runner = runner(activity: activity)
        capture.recording = Array(repeating: 0.1, count: 16_000)

        runner.handle(.hotkeyDown)
        #expect(activity.claims == [.dictation, .liveSession])
        clock.advance(.seconds(1))
        runner.handle(.hotkeyUp)
        #expect(activity.claims.contains(.dictation))

        await runner.waitForTranscription()
        #expect(inserter.inserted == ["Hello there."])
        #expect(activity.claims == [.liveSession])
    }

    @Test func aTapThatGoesNowhereReleasesTheActivity() async {
        let activity = InteractiveActivity()
        let runner = runner(activity: activity)

        runner.handle(.hotkeyDown)
        clock.advance(.milliseconds(100))
        runner.handle(.hotkeyUp)
        #expect(activity.claims == [.dictation])

        await runner.waitForTapWindow()
        #expect(activity.isIdle)
    }

    @Test func holdSpeakReleaseInsertsTheTranscription() async {
        let runner = runner()
        capture.recording = Array(repeating: 0.1, count: 16_000)

        runner.handle(.hotkeyDown)
        #expect(capture.isRecording)
        #expect(indicator.style == .holding)

        clock.advance(.seconds(1))
        runner.handle(.hotkeyUp)
        #expect(!capture.isRecording)
        #expect(!indicator.isVisible)
        await runner.waitForTranscription()

        #expect(inserter.inserted == ["Hello there."])
        #expect(await transcriber.received == [.init(sampleCount: 16_000, language: .english)])
        #expect(runner.controller.state == .idle)
        #expect(runner.lastLatency != nil)
    }

    @Test func keepsTheModelWarmOnlyWhileListening() async {
        let runner = runner()
        capture.recording = Array(repeating: 0.1, count: 16_000)

        press(runner)
        await runner.waitForTranscription()

        #expect(await transcriber.warmth == [.start, .stop])
    }

    @Test func pressIsIgnoredUntilTheModelIsLoaded() {
        let runner = DictationRunner(capture: capture, inserter: inserter, indicator: indicator, transcriber: { nil }, activeLanguage: { .english })

        runner.handle(.hotkeyDown)

        #expect(!capture.isRecording)
        #expect(!indicator.isVisible)
        #expect(runner.controller.state == .idle)
    }

    @Test func accidentalTapIsNotTranscribed() async {
        let runner = runner()
        capture.recording = Array(repeating: 0.1, count: 800)

        press(runner)
        await runner.waitForTranscription()

        #expect(await transcriber.received.isEmpty)
        #expect(inserter.inserted.isEmpty)
        #expect(runner.controller.state == .idle)
    }

    @Test func microphoneFailureLeavesNothingShowing() {
        let runner = runner()
        capture.failsToStart = true

        runner.handle(.hotkeyDown)

        #expect(!indicator.isVisible)
        #expect(runner.controller.state == .idle)
    }

    @Test func phaseGoesFromListeningToTranscribingToIdle() async {
        let runner = runner()
        capture.recording = Array(repeating: 0.1, count: 16_000)
        #expect(runner.phase == .idle)

        runner.handle(.hotkeyDown)
        #expect(runner.phase == .listening)
        clock.advance(.seconds(1))
        runner.handle(.hotkeyUp)
        #expect(runner.phase == .transcribing)
        await runner.waitForTranscription()
        #expect(runner.phase == .idle)
    }

    @Test func aDoubleTapListensThroughTheGapBetweenTaps() {
        let runner = runner()

        runner.handle(.hotkeyDown)
        clock.advance(.milliseconds(100))
        runner.handle(.hotkeyUp)
        #expect(runner.phase == .listening)
        clock.advance(.milliseconds(100))
        runner.handle(.hotkeyDown)
        #expect(runner.phase == .listening)
    }

    /// The menu bar label observes the phase; typing anywhere on the Mac must not redraw it.
    @Test func otherKeysChangeNothingObserved() {
        let runner = runner()
        let changed = Mutex(false)
        withObservationTracking {
            _ = runner.phase
        } onChange: {
            changed.withLock { $0 = true }
        }

        runner.handle(.otherKeyDown)
        runner.handle(.hotkeyUp)
        runner.handle(.otherKeyDown)

        #expect(!changed.withLock { $0 })
    }

    @Test func theStartSoundPlaysBeforeTheMicrophoneOpensAndTheStopSoundAfterItCloses() async {
        let sounds = FakeSounds(capture: capture)
        let runner = DictationRunner(
            capture: capture,
            inserter: inserter,
            indicator: indicator,
            sounds: sounds,
            transcriber: { [transcriber] in transcriber },
            activeLanguage: { .english },
            now: { [clock] in clock.now }
        )
        capture.recording = Array(repeating: 0.1, count: 16_000)

        press(runner)
        await runner.waitForTranscription()

        #expect(sounds.played.map(\.sound) == [.start, .stop])
        #expect(sounds.played.allSatisfy { !$0.whileRecording })
    }

    @Test(arguments: [true, false])
    func aFailureSoundsOnce(microphoneFails: Bool) async {
        let sounds = FakeSounds(capture: capture)
        let runner = DictationRunner(
            capture: capture,
            inserter: inserter,
            indicator: indicator,
            sounds: sounds,
            transcriber: { FakeTranscriber(text: nil) },
            activeLanguage: { .english },
            now: { [clock] in clock.now }
        )
        capture.failsToStart = microphoneFails
        capture.recording = Array(repeating: 0.1, count: 16_000)

        press(runner)
        await runner.waitForTranscription()

        #expect(sounds.played.map(\.sound) == (microphoneFails ? [.start, .failed] : [.start, .stop, .failed]))
    }

    @Test func transcriptionErrorInsertsNothing() async {
        let runner = runner(transcriber: FakeTranscriber(text: nil))
        capture.recording = Array(repeating: 0.1, count: 16_000)

        press(runner)
        await runner.waitForTranscription()

        #expect(inserter.inserted.isEmpty)
        #expect(runner.controller.state == .idle)
    }

    @Test func transcribesInTheActiveLanguageAtRelease() async {
        var language = Language.english
        let runner = DictationRunner(
            capture: capture,
            inserter: inserter,
            indicator: indicator,
            transcriber: { [transcriber] in transcriber },
            activeLanguage: { language },
            now: { [clock] in clock.now }
        )
        capture.recording = Array(repeating: 0.1, count: 16_000)

        runner.handle(.hotkeyDown)
        language = .spanish
        clock.advance(.seconds(1))
        runner.handle(.hotkeyUp)
        await runner.waitForTranscription()

        #expect(await transcriber.received == [.init(sampleCount: 16_000, language: .spanish)])
    }

    @Test func doubleTapListensUntilTheNextTap() async {
        let runner = runner()
        capture.recording = Array(repeating: 0.1, count: 16_000)

        press(runner, for: .milliseconds(100))
        clock.advance(.milliseconds(150))
        runner.handle(.hotkeyDown)
        clock.advance(.milliseconds(100))
        runner.handle(.hotkeyUp)
        await runner.waitForTapWindow()

        #expect(runner.controller.state == .locked)
        #expect(capture.isRecording)
        #expect(indicator.style == .locked)

        clock.advance(.seconds(10))
        press(runner, for: .milliseconds(100))
        await runner.waitForTranscription()

        #expect(!capture.isRecording)
        #expect(!indicator.isVisible)
        #expect(inserter.inserted == ["Hello there."])
        #expect(runner.controller.state == .idle)
    }

    @Test func lonelyTapStopsListeningWhenTheWindowRunsOut() async {
        let runner = runner()

        press(runner, for: .milliseconds(100))
        #expect(indicator.isVisible)
        await runner.waitForTapWindow()

        #expect(runner.controller.state == .idle)
        #expect(!capture.isRecording)
        #expect(!indicator.isVisible)
        #expect(await transcriber.received.isEmpty)
    }

    @Test func remembersEachInsertedDictationNewestFirst() async {
        let runner = runner()
        capture.recording = Array(repeating: 0.1, count: 16_000)

        press(runner)
        await runner.waitForTranscription()
        press(runner)
        await runner.waitForTranscription()

        #expect(runner.history.entries == ["Hello there.", "Hello there."])
    }
}

struct DictationHistoryTests {
    @Test func keepsOnlyTheLatestTwentyNewestFirst() {
        var history = DictationHistory()

        for index in 1...25 {
            history.record("Dictation \(index)")
        }

        #expect(history.entries.count == 20)
        #expect(history.entries.first == "Dictation 25")
        #expect(history.entries.last == "Dictation 6")
    }
}

@MainActor
struct PasteboardTextInserterTests {
    private let pasteboard = NSPasteboard(name: .init("escriba-tests-\(UUID().uuidString)"))
    private let custom = NSPasteboard.PasteboardType("com.example.custom")

    @Test func pastesTheTextThenRestoresEveryItemAndType() async throws {
        let first = NSPasteboardItem()
        first.setString("copied before", forType: .string)
        first.setData(Data([1, 2, 3]), forType: custom)
        let second = NSPasteboardItem()
        second.setString("https://example.com", forType: .URL)
        pasteboard.clearContents()
        pasteboard.writeObjects([first, second])

        var pasteboardAtPaste: String?
        let inserter = PasteboardTextInserter(pasteboard: pasteboard, restoreDelay: .zero) { [pasteboard] in
            pasteboardAtPaste = pasteboard.string(forType: .string)
        }
        await inserter.insertAndRestore("Hello there.").value

        #expect(pasteboardAtPaste == "Hello there.")
        let items = try #require(pasteboard.pasteboardItems)
        #expect(items.count == 2)
        #expect(items[0].string(forType: .string) == "copied before")
        #expect(items[0].data(forType: custom) == Data([1, 2, 3]))
        #expect(items[1].string(forType: .URL) == "https://example.com")
    }

    @Test func marksTheDictatedTextTransient() {
        var types: [NSPasteboard.PasteboardType] = []
        let inserter = PasteboardTextInserter(pasteboard: pasteboard, restoreDelay: .seconds(60)) { [pasteboard] in
            types = pasteboard.types ?? []
        }
        inserter.insertAndRestore("Hello").cancel()

        #expect(types.contains(PasteboardTextInserter.transientType))
    }

    @Test func emptyPasteboardIsRestoredEmpty() async {
        pasteboard.clearContents()
        let inserter = PasteboardTextInserter(pasteboard: pasteboard, restoreDelay: .zero) {}

        await inserter.insertAndRestore("Hello").value

        #expect(pasteboard.pasteboardItems?.isEmpty ?? true)
    }

    @Test func somethingCopiedDuringThePasteIsKept() async {
        pasteboard.clearContents()
        pasteboard.setString("old", forType: .string)
        let inserter = PasteboardTextInserter(pasteboard: pasteboard, restoreDelay: .milliseconds(50)) {}

        let restore = inserter.insertAndRestore("Hello")
        pasteboard.clearContents()
        pasteboard.setString("copied meanwhile", forType: .string)
        await restore.value

        #expect(pasteboard.string(forType: .string) == "copied meanwhile")
    }
}

@MainActor
final class FakeCapture: AudioCapture {
    var recording: [Float] = []
    var failsToStart = false
    private(set) var isRecording = false

    func start() throws {
        if failsToStart { throw MicrophoneCaptureError.unsupportedFormat("test") }
        isRecording = true
    }

    func stop() -> [Float] {
        isRecording = false
        return recording
    }
}

@MainActor
final class RecordingInserter: TextInserter {
    private(set) var inserted: [String] = []

    func insert(_ text: String) {
        inserted.append(text)
    }
}

/// Remembers each sound and whether the microphone was open when it played.
@MainActor
final class FakeSounds: DictationSounds {
    private let capture: FakeCapture
    private(set) var played: [(sound: DictationSound, whileRecording: Bool)] = []

    init(capture: FakeCapture) {
        self.capture = capture
    }

    func play(_ sound: DictationSound) {
        played.append((sound, capture.isRecording))
    }
}

@MainActor
final class FakeIndicator: DictationIndicator {
    private(set) var style: DictationIndicatorStyle?

    var isVisible: Bool { style != nil }

    func show(_ style: DictationIndicatorStyle) { self.style = style }
    func hide() { style = nil }
}

@MainActor
final class ManualClock {
    private(set) var now = ContinuousClock.now

    func advance(_ duration: Duration) {
        now += duration
    }
}

actor FakeTranscriber: Transcriber {
    struct Request: Equatable {
        let sampleCount: Int
        let language: Language
    }

    enum Warmth: Equatable { case start, stop }

    private let text: String?
    private(set) var received: [Request] = []
    private(set) var warmth: [Warmth] = []

    /// A nil `text` makes every transcription fail.
    init(text: String?) {
        self.text = text
    }

    func transcribe(_ samples: [Float], language: Language) async throws -> Transcription {
        received.append(Request(sampleCount: samples.count, language: language))
        guard let text else { throw CancellationError() }
        return Transcription(text: text, words: [])
    }

    func startKeepingWarm() { warmth.append(.start) }
    func stopKeepingWarm() { warmth.append(.stop) }
}

struct SystemDictationSoundsTests {
    @Test(arguments: DictationSound.allCases)
    func eachSoundLoadsAndPlays(sound: DictationSound) throws {
        let player = try AVAudioPlayer(contentsOf: SystemDictationSounds.url(of: sound))
        player.volume = 0
        #expect(player.play())
        player.stop()
    }
}
