import Foundation
import FoundationModels

/// Apple's on-device language model (Apple Intelligence). Nothing it reads or writes leaves the Mac.
public struct AppleSummaryModel: SummaryModel {
    private let model: SystemLanguageModel

    public init() {
        model = .default
    }

    public var unavailability: SummaryUnavailable? {
        switch model.availability {
        case .available: nil
        case .unavailable(.deviceNotEligible): .deviceNotEligible
        case .unavailable(.appleIntelligenceNotEnabled): .appleIntelligenceNotEnabled
        case .unavailable: .modelNotReady
        }
    }

    /// Auto is tried, since only the Transcript knows what it was spoken in.
    public func supports(_ language: Language) -> Bool {
        language == .auto || model.supportedLanguages.contains { $0.languageCode?.identifier == language.rawValue }
    }

    public var contextSize: Int { model.contextSize }

    public func tokenCount(_ text: String) async throws -> Int {
        if #available(macOS 26.4, *) {
            return try await model.tokenCount(for: text)
        }
        // About four bytes a token in Latin scripts and three, one character, in CJK ones; this errs high for both.
        return text.utf8.count / 3 + 1
    }

    public func summarize(instructions: String, prompt: String) -> AsyncThrowingStream<Summary, any Error> {
        let model = model
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let session = LanguageModelSession(model: model, instructions: instructions)
                    for try await snapshot in session.streamResponse(to: prompt, generating: GeneratedSummary.self) {
                        continuation.yield(Summary(snapshot.content))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

@Generable
struct GeneratedSummary {
    @Guide(description: "Two or three sentences on what the transcript is about and what was decided")
    var overview: String
    @Guide(description: "The most important points, one short sentence each")
    var keyPoints: [String]
    @Guide(description: "Things someone agreed or was asked to do")
    var actionItems: [GeneratedActionItem]
}

@Generable
struct GeneratedActionItem {
    @Guide(description: "What will be done")
    var task: String
    @Guide(description: "The name of the speaker who will do it, exactly as written in the transcript; empty if unclear")
    var owner: String?
}

private extension Summary {
    init(_ partial: GeneratedSummary.PartiallyGenerated) {
        self.init(
            overview: partial.overview ?? "",
            keyPoints: partial.keyPoints ?? [],
            actionItems: (partial.actionItems ?? []).compactMap { item in
                guard let task = item.task, !task.isEmpty else { return nil }
                let owner = item.owner.flatMap { $0 }?.trimmingCharacters(in: .whitespaces)
                return ActionItem(task: task, owner: owner?.isEmpty == false ? owner : nil)
            }
        )
    }
}
