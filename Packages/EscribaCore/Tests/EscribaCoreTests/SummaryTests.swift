import Foundation
import Synchronization
import Testing
@testable import EscribaCore

/// A model that counts one token per word, records every request, and answers with `respond`, streamed in two
/// snapshots like a real model writing.
final class FakeSummaryModel: SummaryModel {
    struct Request: Equatable {
        let instructions: String
        let prompt: String
    }

    let unavailability: SummaryUnavailable?
    let contextSize: Int
    private let supported: Set<Language>
    private let respond: @Sendable (Request) -> Summary
    private let recorded = Mutex<[Request]>([])

    var requests: [Request] { recorded.withLock { $0 } }

    init(
        unavailability: SummaryUnavailable? = nil,
        supported: Set<Language> = Set(Language.allCases),
        contextSize: Int = 10_000,
        respond: @escaping @Sendable (Request) -> Summary = { _ in Summary(overview: "A meeting.") }
    ) {
        self.unavailability = unavailability
        self.supported = supported
        self.contextSize = contextSize
        self.respond = respond
    }

    func supports(_ language: Language) -> Bool { supported.contains(language) }

    func tokenCount(_ text: String) async throws -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    func summarize(instructions: String, prompt: String) -> AsyncThrowingStream<Summary, any Error> {
        let request = Request(instructions: instructions, prompt: prompt)
        recorded.withLock { $0.append(request) }
        let summary = respond(request)
        return AsyncThrowingStream { continuation in
            continuation.yield(Summary(overview: String(summary.overview.prefix(3))))
            continuation.yield(summary)
            continuation.finish()
        }
    }

    /// The prompt budget the Summarizer leaves for each request beside `instructions`.
    func budget(beside instructions: String) async throws -> Int {
        contextSize - Summarizer.responseAllowance - (try await tokenCount(instructions))
    }

    /// A context that leaves `budget` prompt tokens beside the longer of the two instructions.
    static func contextSize(leavingBudget budget: Int) -> Int {
        let instructions = [Summarizer.transcriptInstructions, Summarizer.combiningInstructions]
            .map { $0.split(whereSeparator: \.isWhitespace).count }.max()!
        return Summarizer.responseAllowance + instructions + budget
    }
}

private final class ProgressLog: Sendable {
    private let events = Mutex<[Summarizer.Progress]>([])
    var all: [Summarizer.Progress] { events.withLock { $0 } }
    func append(_ progress: Summarizer.Progress) { events.withLock { $0.append(progress) } }
}

@Suite struct SummaryTests {
    static func meeting(utterances count: Int, wordsEach: Int = 10, language: Language = .english) -> Transcript {
        Transcript(
            title: "Planning",
            language: language,
            stage: .finalized,
            speakers: [Speaker(id: 1, label: "Ana"), Speaker(id: 2), Speaker(id: 3, role: .me)],
            utterances: (0..<count).map { index in
                let words = (0..<wordsEach).map { "u\(index)w\($0)" }.joined(separator: " ")
                return Utterance(speaker: index % 3 + 1, start: Double(index), end: Double(index) + 0.9, text: words, words: [])
            }
        )
    }

    @Test func aShortTranscriptIsSummarizedInOneStreamedRequestNamingItsSpeakers() async throws {
        let model = FakeSummaryModel { _ in Summary(overview: "Ana plans the launch.", keyPoints: ["Launch Friday"]) }
        let log = ProgressLog()

        let summary = try await Summarizer(model: model).summarize(Self.meeting(utterances: 3), progress: log.append)

        #expect(summary == Summary(overview: "Ana plans the launch.", keyPoints: ["Launch Friday"]))
        #expect(model.requests.count == 1)
        #expect(model.requests[0].instructions == Summarizer.transcriptInstructions)
        #expect(model.requests[0].prompt.split(separator: "\n").map { $0.prefix(while: { $0 != ":" }) } == ["Ana", "Speaker 2", "Me"])
        #expect(log.all == [.writing(Summary(overview: "Ana")), .writing(summary)])
    }

    @Test func aLongTranscriptIsSummarizedInPartsThenThePartSummariesAreCombined() async throws {
        let model = FakeSummaryModel(contextSize: FakeSummaryModel.contextSize(leavingBudget: 100)) { request in
            Summary(overview: request.instructions == Summarizer.combiningInstructions ? "The whole meeting." : "One part.")
        }
        let log = ProgressLog()
        // 30 Utterances of 11 to 13 tokens are about 370 tokens, so several parts of at most 100.
        let transcript = Self.meeting(utterances: 30)

        let summary = try await Summarizer(model: model).summarize(transcript, progress: log.append)

        #expect(summary.overview == "The whole meeting.")
        let parts = model.requests.filter { $0.instructions == Summarizer.transcriptInstructions }
        let combining = model.requests.filter { $0.instructions == Summarizer.combiningInstructions }
        #expect(parts.count >= 4)
        #expect(combining.count == 1)
        #expect(model.requests.last == combining.first)
        let budget = try await model.budget(beside: Summarizer.transcriptInstructions)
        for part in parts {
            #expect(try await model.tokenCount(part.prompt) <= budget)
        }
        #expect(parts.map(\.prompt).joined(separator: "\n") == Summarizer.lines(of: transcript).joined(separator: "\n"))
        #expect(combining[0].prompt.contains("Part 1 of \(parts.count)\nOverview: One part."))
        #expect(combining[0].prompt.contains("Part \(parts.count) of \(parts.count)"))
        #expect(log.all.filter { if case .reading = $0 { true } else { false } }
            == (1...parts.count).map { .reading(part: $0, of: parts.count) })
        #expect(log.all.last == .writing(summary))
    }

    @Test func partSummariesTooLongForOneRequestAreCombinedInRounds() async throws {
        let filler = Array(repeating: "point", count: 30).joined(separator: " ")
        let model = FakeSummaryModel(contextSize: FakeSummaryModel.contextSize(leavingBudget: 100)) { _ in
            Summary(overview: filler)
        }

        _ = try await Summarizer(model: model).summarize(Self.meeting(utterances: 60))

        let combining = model.requests.filter { $0.instructions == Summarizer.combiningInstructions }
        #expect(combining.count > 1)
        let budget = try await model.budget(beside: Summarizer.combiningInstructions)
        for request in combining {
            #expect(try await model.tokenCount(request.prompt) <= budget)
        }
    }

    @Test func anUtteranceLongerThanARequestIsCutBetweenWords() async throws {
        let model = FakeSummaryModel(contextSize: FakeSummaryModel.contextSize(leavingBudget: 50))
        let transcript = Self.meeting(utterances: 1, wordsEach: 120)

        _ = try await Summarizer(model: model).summarize(transcript)

        let parts = model.requests.filter { $0.instructions == Summarizer.transcriptInstructions }
        #expect(parts.count > 1)
        let words = parts.flatMap { $0.prompt.split(whereSeparator: \.isWhitespace) }
        #expect(words == Summarizer.lines(of: transcript)[0].split(whereSeparator: \.isWhitespace))
    }

    @Test func ownersAreKeptOnlyForSpeakerLabelsAndMe() async throws {
        let model = FakeSummaryModel { _ in
            Summary(overview: "Tasks.", actionItems: [
                .init(task: "Send the deck", owner: "Ana"),
                .init(task: "Book the room", owner: "Me"),
                .init(task: "Call the vendor", owner: "Speaker 2"),
                .init(task: "Review the budget", owner: "Carlos"),
                .init(task: "Write notes"),
            ])
        }

        let summary = try await Summarizer(model: model).summarize(Self.meeting(utterances: 3))

        #expect(summary.actionItems.map(\.owner) == ["Ana", "Me", nil, nil, nil])
    }

    @Test(arguments: [SummaryUnavailable.appleIntelligenceNotEnabled, .modelNotReady, .deviceNotEligible])
    func anUnavailableModelExplainsWhyWithoutARequest(reason: SummaryUnavailable) async throws {
        let model = FakeSummaryModel(unavailability: reason)
        let summarizer = Summarizer(model: model)

        #expect(summarizer.unavailability(for: Self.meeting(utterances: 3)) == reason)
        await #expect(throws: reason) { try await summarizer.summarize(Self.meeting(utterances: 3)) }
        #expect(model.requests.isEmpty)
        #expect(!reason.explanation.isEmpty)
    }

    @Test func aLanguageTheModelDoesntSupportExplainsWhy() async throws {
        let model = FakeSummaryModel(supported: [.english])
        let transcript = Self.meeting(utterances: 3, language: .polish)

        await #expect(throws: SummaryUnavailable.unsupportedLanguage(.polish)) {
            try await Summarizer(model: model).summarize(transcript)
        }
        #expect(model.requests.isEmpty)
    }

    // MARK: Persistence

    static let summary = Summary(
        overview: "Ana and Me planned the launch.",
        keyPoints: ["Launch moves to Friday", "Budget is approved"],
        actionItems: [.init(task: "Send the deck", owner: "Ana"), .init(task: "Book the room")]
    )

    @MainActor @Test func aSummarySurvivesReopeningTheLibrary() throws {
        let storeURL = URL.temporaryDirectory.appending(path: "EscribaCoreTests-\(UUID().uuidString)/Library.store")
        var transcript = Self.meeting(utterances: 3)
        transcript.summary = Self.summary
        do {
            try Library(storeURL: storeURL).save(transcript)
        }

        #expect(try Library(storeURL: storeURL).transcripts() == [transcript])
    }

    @MainActor @Test func transcriptsStoredBeforeSummariesExistedHaveNone() throws {
        let record = try TranscriptRecord(Self.meeting(utterances: 1))
        record.content = Data(#"{"stage": "finalized", "speakers": [{"id": 1}], "utterances": []}"#.utf8)

        let transcript = try record.transcript()

        #expect(transcript.summary == nil)
        #expect(transcript.speakers == [Speaker(id: 1)])
    }

    @Test func reFinalizeKeepsTheSummary() async throws {
        var prior = Transcript(title: "Interview", language: .spanish, stage: .finalized)
        prior.summary = Self.summary

        let transcript = try await Finalizer(transcriber: WordSampleTranscriber(), diarizer: OneVoiceDiarizer())
            .finalize(tracks: [SyntheticSpeech(wordCount: 20).track], language: .spanish, prior: prior)

        #expect(transcript.summary == Self.summary)
    }

    // MARK: Export

    static var summarized: Transcript {
        var transcript = Transcript(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000072")!,
            title: "Launch",
            createdAt: Date(timeIntervalSince1970: 1_765_000_000),
            language: .english,
            stage: .finalized,
            speakers: [Speaker(id: 1, label: "Ana"), Speaker(id: 2, role: .me)],
            utterances: [
                Utterance(speaker: 1, start: 1, end: 3, text: "I'll send the deck.", words: []),
                Utterance(speaker: 2, start: 4, end: 6, text: "Great.", words: []),
            ]
        )
        transcript.summary = summary
        return transcript
    }

    @Test func markdownPutsTheSummaryBeforeTheTranscript() {
        #expect(Exporter.export(Self.summarized, format: .markdown) == """
        # Launch

        ## Summary

        Ana and Me planned the launch.

        ### Key points

        - Launch moves to Friday
        - Budget is approved

        ### Action items

        - [ ] Send the deck (Ana)
        - [ ] Book the room

        ## Transcript

        **Ana** [00:00:01]
        I'll send the deck.

        **Me** [00:00:04]
        Great.

        """)
    }

    @Test func jsonIncludesTheSummaryAndReadsBack() throws {
        let json = Exporter.export(Self.summarized, format: .json)

        #expect(json.contains(#""summary" : {"#))
        #expect(json.contains(#""owner" : "Ana""#))
        #expect(try JSONDecoder.iso8601.decode(Transcript.self, from: Data(json.utf8)) == Self.summarized)
    }

    @Test func jsonOfATranscriptWithoutASummaryHasNoSummaryKey() {
        var transcript = Self.summarized
        transcript.summary = nil

        #expect(!Exporter.export(transcript, format: .json).contains("summary"))
    }

    @Test func obsidianNoteLinksTheOwnerOfAnActionItem() {
        let note = ObsidianNote.render(Self.summarized, source: .file(name: "launch.m4a"), wikilinks: true, timeZone: .gmt)

        #expect(note.hasSuffix("""
        # Launch

        ## Summary

        Ana and Me planned the launch.

        ### Key points

        - Launch moves to Friday
        - Budget is approved

        ### Action items

        - [ ] Send the deck ([[Ana]])
        - [ ] Book the room

        ## Transcript

        **[[Ana]]** [00:00:01]: I'll send the deck.

        **Me** [00:00:04]: Great.

        """))
    }
}

private extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
