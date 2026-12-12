import Foundation
import Testing
@testable import EscribaCore

struct DictationVocabularyTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let transcript: String
        let language: Language
        let expected: String
        var testDescription: String { "\(language.rawValue): \(transcript)" }

        init(_ transcript: String, _ expected: String) {
            self.init(transcript, .english, expected)
        }

        init(_ transcript: String, _ language: Language, _ expected: String) {
            self.transcript = transcript
            self.language = language
            self.expected = expected
        }
    }

    private static let replacements = DictationVocabulary(replacements: [
        Replacement(spoken: "escriba", written: "Escriba"),
        Replacement(spoken: "cohere metal", written: "cohere-metal"),
        Replacement(spoken: "my phone", written: "iPhone"),
        Replacement(spoken: "dollar one", written: "$1 \\0"),
        Replacement(spoken: "c++", written: "C++"),
        Replacement(spoken: "a", written: "b"),
        Replacement(spoken: "b", written: "c"),
        Replacement(spoken: "   ", written: "ignored"),
    ], commandsEnabled: false)

    @Test(arguments: [
        Case("I dictate with escriba daily", "I dictate with Escriba daily"),
        Case("ESCRIBA and Escriba", "Escriba and Escriba"),
        Case("Escribano isn't escriba's", "Escribano isn't Escriba's"),
        Case("build cohere   metal now", "build cohere-metal now"),
        Case("Cohere metal.", "cohere-metal."),
        Case("New line. my phone", "New line. iPhone"),
        Case("pay dollar one", "pay $1 \\0"),
        Case("I write c++ code", "I write C++ code"),
        Case("a b", "b c"),
        Case("hola escriba", .french, "hola Escriba"),
    ])
    func replacementsMatchWholeWordsRegardlessOfCase(_ test: Case) {
        #expect(Self.replacements.apply(to: test.transcript, language: test.language) == test.expected)
    }

    @Test(arguments: [
        Case("Hello comma how are you question mark", "Hello, how are you?"),
        Case("Hello, comma, how are you?", "Hello, how are you?"),
        Case("hello, comma", "hello,"),
        Case("It's done. Period.", "It's done."),
        Case("It's done period it works", "It's done. It works"),
        Case("Is it ready? Question mark.", "Is it ready?"),
        Case("Wow exclamation point", "Wow!"),
        Case("Items colon apples semicolon pears full stop", "Items: apples; pears."),
        Case("First line. New line. Second line.", "First line.\nSecond line."),
        Case("first line new line second line", "first line\nSecond line"),
        Case("Dear Ana, new paragraph. thanks for writing", "Dear Ana,\n\nThanks for writing"),
        Case("Sign here new line", "Sign here\n"),
        Case("A periodic comma-free colonnade", "A periodic comma-free colonnade"),
        Case("Hola coma qué tal punto", .spanish, "Hola, qué tal."),
        Case("Uno punto y coma dos", .spanish, "Uno; dos"),
        Case("Llegó punto y seguido luego se fue", .spanish, "Llegó. Luego se fue"),
        Case("Lista dos puntos pan", .spanish, "Lista: pan"),
        Case("Dime abre interrogación cómo estás cierra interrogación", .spanish, "Dime ¿cómo estás?"),
        Case("Abre exclamación qué bien cierra exclamación", .spanish, "¡Qué bien!"),
        Case("Bien punto abre interrogación y tú cierra interrogación", .spanish, "Bien. ¿Y tú?"),
        Case("Hola nueva línea adiós", .spanish, "Hola\nAdiós"),
        Case("Hola nueva linea adiós", .spanish, "Hola\nAdiós"),
        Case("Hola nuevo parrafo adiós", .spanish, "Hola\n\nAdiós"),
        Case("Hello comma world", .spanish, "Hello comma world"),
        Case("Hola coma mundo", .english, "Hola coma mundo"),
        Case("Bonjour comma", .french, "Bonjour comma"),
        Case("Hola coma hello comma", .auto, "Hola, hello,"),
    ])
    func spokenCommandsWriteTheirTextInTheirLanguage(_ test: Case) {
        #expect(DictationVocabulary(commandsEnabled: true).apply(to: test.transcript, language: test.language) == test.expected)
    }

    @Test func commandsAreOffUnlessTurnedOn() {
        #expect(!DictationVocabulary().commandsEnabled)
        #expect(DictationVocabulary().apply(to: "A trial period comma new line", language: .english) == "A trial period comma new line")
        #expect(DictationVocabulary().apply(to: "A las tres en punto", language: .spanish) == "A las tres en punto")
    }

    @Test func aReplacementWinsOverACommandWithTheSameWords() {
        let vocabulary = DictationVocabulary(replacements: [Replacement(spoken: "period", written: "Period")], commandsEnabled: true)
        #expect(vocabulary.apply(to: "the period comma ends", language: .english) == "the Period, ends")
    }

    @Test func aReplacementIsWrittenAsTypedAtTheStartOfASentence() {
        let vocabulary = DictationVocabulary(replacements: [Replacement(spoken: "my phone", written: "iPhone")], commandsEnabled: true)
        #expect(vocabulary.apply(to: "Done period my phone works", language: .english) == "Done. iPhone works")
    }
}

struct DictationVocabularySettingsTests {
    @Test func remembersTheVocabulary() throws {
        let name = "DictationVocabularySettingsTests.remembers"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        let settings = DictationSettings(defaults: defaults)
        #expect(settings.vocabulary == DictationVocabulary())

        let vocabulary = DictationVocabulary(replacements: [Replacement(spoken: "escriba", written: "Escriba")], commandsEnabled: true)
        settings.vocabulary = vocabulary
        #expect(DictationSettings(defaults: defaults).vocabulary == vocabulary)

        defaults.set(Data("damaged".utf8), forKey: "dictation.vocabulary")
        #expect(DictationSettings(defaults: defaults).vocabulary == DictationVocabulary())
    }
}

@MainActor
struct DictationVocabularyRunnerTests {
    private let capture = FakeCapture()
    private let inserter = RecordingInserter()
    private let clock = ManualClock()

    private func dictate(_ transcript: String, in language: Language, with vocabulary: DictationVocabulary?) async -> DictationRunner {
        let transcriber = FakeTranscriber(text: transcript)
        let runner = if let vocabulary {
            DictationRunner(
                capture: capture, inserter: inserter, indicator: FakeIndicator(), transcriber: { transcriber },
                activeLanguage: { language }, vocabulary: { vocabulary }, now: { [clock] in clock.now }
            )
        } else {
            DictationRunner(
                capture: capture, inserter: inserter, indicator: FakeIndicator(), transcriber: { transcriber },
                activeLanguage: { language }, now: { [clock] in clock.now }
            )
        }
        capture.recording = Array(repeating: 0.1, count: 16_000)
        runner.handle(.hotkeyDown)
        clock.advance(.seconds(1))
        runner.handle(.hotkeyUp)
        await runner.waitForTranscription()
        return runner
    }

    @Test func insertsAndRemembersTheTextAfterTheVocabulary() async {
        let vocabulary = DictationVocabulary(replacements: [Replacement(spoken: "escriba", written: "Escriba")], commandsEnabled: true)
        let runner = await dictate(" hola escriba coma qué tal ", in: .spanish, with: vocabulary)
        #expect(inserter.inserted == ["hola Escriba, qué tal"])
        #expect(runner.history.entries == ["hola Escriba, qué tal"])
    }

    @Test func keepsATrailingLineBreak() async {
        _ = await dictate("Sign here new line", in: .english, with: DictationVocabulary(commandsEnabled: true))
        #expect(inserter.inserted == ["Sign here\n"])
    }

    @Test func leavesTextAloneWithoutAVocabulary() async {
        _ = await dictate("Hello comma world", in: .english, with: nil)
        #expect(inserter.inserted == ["Hello comma world"])
    }
}
