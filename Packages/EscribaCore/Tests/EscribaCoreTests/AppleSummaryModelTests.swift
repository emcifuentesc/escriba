import Foundation
import Testing
@testable import EscribaCore

/// Apple's real on-device model over a made-up meeting. Skipped where Apple Intelligence isn't available, as in CI.
@Suite(.enabled(if: AppleSummaryModel().unavailability == nil, "needs Apple Intelligence"), .serialized)
struct AppleSummaryModelTests {
    static let meeting = Transcript(
        title: "Launch sync",
        language: .english,
        stage: .finalized,
        speakers: [Speaker(id: 1, label: "Ana"), Speaker(id: 2, role: .me), Speaker(id: 3)],
        utterances: [
            "Ana: The launch moves from Thursday to Friday because the store review is still pending.",
            "Me: Fine. The budget for the launch ads was approved this morning, twelve thousand dollars.",
            "Speaker 3: Do we still need new screenshots for the store page?",
            "Ana: Yes. I'll make the new screenshots by Wednesday.",
            "Me: And I'll email the press list on Friday morning once we're live.",
            "Speaker 3: Sounds good, I'll keep an eye on the crash reports after launch.",
        ].enumerated().map { index, line in
            let speaker = line.hasPrefix("Ana") ? 1 : line.hasPrefix("Me") ? 2 : 3
            let text = String(line.drop { $0 != ":" }.dropFirst(2))
            return Utterance(speaker: speaker, start: Double(index * 10), end: Double(index * 10 + 8), text: text, words: [])
        }
    )

    @Test func summarizesAShortMeetingInOneRequest() async throws {
        let summary = try await Summarizer(model: AppleSummaryModel()).summarize(Self.meeting)
        print("Apple summary:", summary)

        #expect(!summary.overview.isEmpty)
        #expect(!summary.keyPoints.isEmpty)
        #expect(!summary.actionItems.isEmpty)
        #expect(summary.actionItems.allSatisfy { $0.owner == nil || ["Ana", "Me"].contains($0.owner!) })
    }

    /// A context small enough that the meeting, repeated, takes several parts and a combining round.
    @Test func summarizesALongMeetingInParts() async throws {
        var long = Self.meeting
        long.utterances = Array(repeating: Self.meeting.utterances, count: 8).flatMap { $0 }
        let model = SmallContext(model: AppleSummaryModel(), contextSize: 2_000)

        let summary = try await Summarizer(model: model).summarize(long)
        print("Apple summary in parts:", summary)

        #expect(!summary.overview.isEmpty)
    }

    struct SmallContext: SummaryModel {
        let model: AppleSummaryModel
        let contextSize: Int
        var unavailability: SummaryUnavailable? { model.unavailability }
        func supports(_ language: Language) -> Bool { model.supports(language) }
        func tokenCount(_ text: String) async throws -> Int { try await model.tokenCount(text) }
        func summarize(instructions: String, prompt: String) -> AsyncThrowingStream<Summary, any Error> {
            model.summarize(instructions: instructions, prompt: prompt)
        }
    }
}
