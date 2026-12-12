import Foundation
import Testing
@testable import EscribaCore

@Suite struct LibrarySearchTests {
    static func transcript(_ title: String, _ lines: String...) -> Transcript {
        Transcript(
            title: title,
            language: .spanish,
            speakers: [Speaker(id: 1)],
            utterances: lines.enumerated().map { index, line in
                Utterance(speaker: 1, start: Double(index), end: Double(index) + 1, text: line, words: [])
            }
        )
    }

    let planning = transcript("Reunión de planificación", "Revisamos el presupuesto del año.")
    let interview = transcript("Entrevista con Ana", "¿Cuál es tu canción favorita?", "Me gusta la música en español.")
    let standup = transcript("Daily standup", "Nothing blocked today.")
    let search = LibrarySearch()

    var library: [Transcript] { [planning, interview, standup] }

    func results(_ query: String, in transcripts: [Transcript]? = nil) -> [Transcript] {
        search.results(for: LibraryQuery(query), in: transcripts ?? library)
    }

    @Test func anEmptyQueryKeepsEveryTranscriptInOrder() {
        #expect(results("") == library)
        #expect(results("   ") == library)
    }

    @Test func titlesMatchIgnoringCaseAndAccents() {
        #expect(results("reunion") == [planning])
        #expect(results("REUNIÓN") == [planning])
        #expect(results("Planificacion") == [planning])
    }

    @Test func utteranceTextMatchesIgnoringCaseAndAccents() {
        #expect(results("cancion") == [interview])
        #expect(results("MUSICA") == [interview])
        #expect(results("Espanol") == [interview])
        #expect(results("presupuesto") == [planning])
    }

    @Test func anAccentInTheQueryStillFindsUnaccentedText() {
        #expect(results("tódáy") == [standup])
        #expect(results("dél") == [planning])
    }

    @Test func decomposedAccentsMatchPrecomposedOnes() {
        #expect(results("cancio\u{301}n") == [interview])
    }

    @Test func everyWordMustAppearInTheTitleOrTheText() {
        #expect(results("ana musica") == [interview])
        #expect(results("ana presupuesto").isEmpty)
    }

    @Test func aWordNeverSpansTwoUtterances() {
        #expect(results("favorita? me") == [interview])
        #expect(results("favorita?me").isEmpty)
    }

    @Test func noMatchLeavesNothing() {
        #expect(results("zanahoria").isEmpty)
    }

    @Test func aRenamedOrEditedTranscriptIsSearchedAsItIsNow() {
        #expect(results("retro").isEmpty)

        var renamed = standup
        renamed.title = "Retro del sprint"
        var edited = planning
        edited.utterances[0].text = "Hablamos de la zanahoria."

        #expect(results("retro", in: [edited, interview, renamed]) == [renamed])
        #expect(results("zanahoria", in: [edited, interview, renamed]) == [edited])
        #expect(results("presupuesto", in: [edited, interview, renamed]).isEmpty)
    }

    /// A few hundred hour-long Transcripts: about 9,000 words each.
    static let threeHundredHours = {
        let words = ["reunión", "presupuesto", "año", "canción", "música", "español", "equipo", "mañana", "decisión", "proyecto"]
        var generator = SystemRandomNumberGenerator()
        return (0..<300).map { n in
            Transcript(title: "Reunión \(n)", language: .spanish, speakers: [Speaker(id: 1)], utterances: (0..<900).map { i in
                let text = (0..<10).map { _ in words.randomElement(using: &generator)! }.joined(separator: " ")
                return Utterance(speaker: 1, start: Double(i) * 4, end: Double(i) * 4 + 3, text: text, words: [])
            })
        }
    }()

    @Test func searchingThreeHundredHoursFindsTheOneTranscript() {
        #expect(search.results(for: LibraryQuery("zanahoria"), in: Self.threeHundredHours).isEmpty)
        #expect(search.results(for: LibraryQuery("reunion 299 decision"), in: Self.threeHundredHours).map(\.title) == ["Reunión 299"])
    }

    @Test(.timedLocallyOnly) func searchingThreeHundredHoursStaysInteractive() {
        let hours = Self.threeHundredHours
        let elapsed = ContinuousClock().measure { _ = search.results(for: LibraryQuery("reunion 299 decision"), in: hours) }

        #expect(elapsed < .milliseconds(500), "searching took \(elapsed)")
    }
}
