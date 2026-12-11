import Testing

@Suite struct WordErrorRateTests {
    @Test func sameWordsInAnotherCaseAndPunctuationAreNoErrors() {
        let wer = WordErrorRate(reference: "Hola, ¿qué tal el viaje?", hypothesis: "hola qué tal, el viaje.")
        #expect(wer.errors == 0)
        #expect(wer.rate == 0)
        #expect(wer.referenceWords == 5)
    }

    @Test func countsSubstitutionsDeletionsAndInsertions() {
        let wer = WordErrorRate(reference: "send the new version before lunch", hypothesis: "send a new version before the lunch break")
        #expect(wer.substitutions == 1)
        #expect(wer.deletions == 0)
        #expect(wer.insertions == 2)
        #expect(wer.rate == 3.0 / 6.0)

        let dropped = WordErrorRate(reference: "fix the labels on the chart", hypothesis: "fix labels chart")
        #expect(dropped.deletions == 3)
        #expect(dropped.errors == 3)
    }

    @Test func aMissingAccentIsAnError() {
        #expect(WordErrorRate(reference: "Sí, fuimos el sábado", hypothesis: "si fuimos el sabado").substitutions == 2)
    }

    @Test func composedAndDecomposedAccentsAreTheSameWord() {
        #expect(WordErrorRate(reference: "buen\u{00ED}sima despu\u{00E9}s", hypothesis: "bueni\u{0301}sima despue\u{0301}s").errors == 0)
    }

    @Test func apostrophesStayInsideWordsWhicheverQuoteIsUsed() {
        #expect(WordErrorRate.words("I'll say \u{2018}that\u{2019}s fair\u{2019}") == ["i'll", "say", "that's", "fair"])
        #expect(WordErrorRate(reference: "That's fair", hypothesis: "That\u{2019}s fair.").errors == 0)
        #expect(WordErrorRate(reference: "That's fair", hypothesis: "That is fair").errors == 2)
    }

    @Test func hyphensAndDashesSplitWords() {
        #expect(WordErrorRate.words("well-known — mid-week") == ["well", "known", "mid", "week"])
    }

    @Test func emptyTexts() {
        #expect(WordErrorRate(reference: "", hypothesis: "").rate == 0)
        #expect(WordErrorRate(reference: "", hypothesis: "hello").rate == 1)
        #expect(WordErrorRate(reference: "hello there", hypothesis: "").rate == 1)
    }
}
