import EscribaCore
import Observation
import os

/// Summaries being written with Apple's on-device model, one per Transcript at a time.
@MainActor @Observable
final class SummaryFeature {
    /// On means each Transcript is summarized when Finalize first finishes it.
    static let automaticKey = "summary.automatic"

    enum Run: Equatable {
        case reading(part: Int, of: Int)
        /// The Summary so far, as the model writes it.
        case writing(Summary?)
        /// Why it couldn't be summarized, shown until dismissed or tried again.
        case failed(String)
    }

    private(set) var runs: [Transcript.ID: Run] = [:]
    @ObservationIgnored private var tasks: [Transcript.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private let summarizer = Summarizer(model: AppleSummaryModel())
    nonisolated private static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "summary")

    func isRunning(_ id: Transcript.ID) -> Bool { tasks[id] != nil }

    func unavailability(for transcript: Transcript) -> SummaryUnavailable? {
        summarizer.unavailability(for: transcript)
    }

    /// Summarizes the Transcript and hands the Summary to `keep`. When the model can't run, the run fails with the reason.
    func summarize(_ transcript: Transcript, keep: @escaping @MainActor (Summary) -> Void) {
        let id = transcript.id
        guard tasks[id] == nil else { return }
        if let reason = summarizer.unavailability(for: transcript) {
            runs[id] = .failed(reason.explanation)
            return
        }
        runs[id] = .writing(nil)
        tasks[id] = Task { [summarizer] in
            do {
                let summary = try await summarizer.summarize(transcript) { progress in
                    Task { @MainActor [weak self] in self?.show(progress, for: id) }
                }
                keep(summary)
                runs[id] = nil
                Self.log.info("Summarized a Transcript: \(summary.keyPoints.count) key points, \(summary.actionItems.count) action items")
            } catch is CancellationError {
                runs[id] = nil
            } catch {
                Self.log.error("Summarizing failed: \(error, privacy: .public)")
                runs[id] = .failed((error as? SummaryUnavailable)?.explanation ?? error.localizedDescription)
            }
            tasks[id] = nil
        }
    }

    /// Progress hops to the main actor, so it can arrive after the run has ended; that progress is dropped.
    private func show(_ progress: Summarizer.Progress, for id: Transcript.ID) {
        guard tasks[id] != nil else { return }
        switch progress {
        case .reading(let part, let count): runs[id] = .reading(part: part, of: count)
        case .writing(let summary): runs[id] = .writing(summary)
        }
    }

    func cancel(_ id: Transcript.ID) {
        tasks.removeValue(forKey: id)?.cancel()
        runs[id] = nil
    }

    func dismissFailure(_ id: Transcript.ID) {
        if case .failed = runs[id] { runs[id] = nil }
    }
}
