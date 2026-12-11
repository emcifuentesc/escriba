import Foundation

/// The word error rate of a transcription against the text that was spoken: the fewest word substitutions, deletions
/// and insertions that turn one into the other, over the number of words spoken.
/// Words are compared without case or punctuation. Accents count: "sí" and "si" are different words, though the same
/// accented letter composed or decomposed is one.
struct WordErrorRate: Equatable, CustomStringConvertible {
    let substitutions: Int
    let deletions: Int
    let insertions: Int
    let referenceWords: Int

    var errors: Int { substitutions + deletions + insertions }

    var rate: Double {
        referenceWords == 0 ? (errors == 0 ? 0 : 1) : Double(errors) / Double(referenceWords)
    }

    var description: String {
        String(format: "WER %.1f%% (%d sub, %d del, %d ins of %d words)", rate * 100, substitutions, deletions, insertions, referenceWords)
    }

    init(reference: String, hypothesis: String) {
        let expected = Self.words(reference)
        let actual = Self.words(hypothesis)
        // cost[i][j] turns the first i expected words into the first j actual words.
        var cost = Array(repeating: Array(repeating: 0, count: actual.count + 1), count: expected.count + 1)
        for i in 0...expected.count { cost[i][0] = i }
        for j in 0...actual.count { cost[0][j] = j }
        for i in stride(from: 1, through: expected.count, by: 1) {
            for j in stride(from: 1, through: actual.count, by: 1) {
                let match = cost[i - 1][j - 1] + (expected[i - 1] == actual[j - 1] ? 0 : 1)
                cost[i][j] = min(match, cost[i - 1][j] + 1, cost[i][j - 1] + 1)
            }
        }
        var substitutions = 0, deletions = 0, insertions = 0
        var i = expected.count, j = actual.count
        while i > 0 || j > 0 {
            if i > 0, j > 0, cost[i][j] == cost[i - 1][j - 1] + (expected[i - 1] == actual[j - 1] ? 0 : 1) {
                if expected[i - 1] != actual[j - 1] { substitutions += 1 }
                i -= 1; j -= 1
            } else if i > 0, cost[i][j] == cost[i - 1][j] + 1 {
                deletions += 1; i -= 1
            } else {
                insertions += 1; j -= 1
            }
        }
        self.substitutions = substitutions
        self.deletions = deletions
        self.insertions = insertions
        referenceWords = expected.count
    }

    static func words(_ text: String) -> [String] {
        text.lowercased()
            .replacing("\u{2019}", with: "'")
            .replacing("\u{2018}", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { !$0.isEmpty }
    }
}
