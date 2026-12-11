import AppKit
import Testing
@testable import EscribaCore

@MainActor
struct DictationRunnerTests {
    private let capture = FakeCapture()
    private let inserter = RecordingInserter()
    private let indicator = FakeIndicator()
    private let transcriber = FakeTranscriber(text: "Hello there.")

    private func runner(transcriber: (any Transcriber)? = nil) -> DictationRunner {
        let model = transcriber ?? self.transcriber
        return DictationRunner(capture: capture, inserter: inserter, indicator: indicator, transcriber: { model })
    }

    @Test func holdSpeakReleaseInsertsTheTranscription() async {
        let runner = runner()
        capture.recording = Array(repeating: 0.1, count: 16_000)

        runner.handle(.hotkeyDown)
        #expect(capture.isRecording)
        #expect(indicator.isVisible)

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

        runner.handle(.hotkeyDown)
        runner.handle(.hotkeyUp)
        await runner.waitForTranscription()

        #expect(await transcriber.warmth == [.start, .stop])
    }

    @Test func pressIsIgnoredUntilTheModelIsLoaded() {
        let runner = DictationRunner(capture: capture, inserter: inserter, indicator: indicator, transcriber: { nil })

        runner.handle(.hotkeyDown)

        #expect(!capture.isRecording)
        #expect(!indicator.isVisible)
        #expect(runner.controller.state == .idle)
    }

    @Test func accidentalTapIsNotTranscribed() async {
        let runner = runner()
        capture.recording = Array(repeating: 0.1, count: 800)

        runner.handle(.hotkeyDown)
        runner.handle(.hotkeyUp)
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

    @Test func transcriptionErrorInsertsNothing() async {
        let runner = runner(transcriber: FakeTranscriber(text: nil))
        capture.recording = Array(repeating: 0.1, count: 16_000)

        runner.handle(.hotkeyDown)
        runner.handle(.hotkeyUp)
        await runner.waitForTranscription()

        #expect(inserter.inserted.isEmpty)
        #expect(runner.controller.state == .idle)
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

@MainActor
final class FakeIndicator: DictationIndicator {
    private(set) var isVisible = false

    func show() { isVisible = true }
    func hide() { isVisible = false }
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
