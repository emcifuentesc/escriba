import Foundation
import Observation

/// The stages a running Queue item goes through, in order.
public enum TranscriptionPhase: Sendable, Comparable {
    /// Waiting for the speech model and getting the speaker models ready, downloading them the first time.
    case preparing
    case decoding
    /// The Finalize pass, which transcribes and identifies Speakers at the same time.
    case finalizing
}

/// One File Transcription or Finalize pass waiting in, or run by, the Queue.
public struct QueueItem: Identifiable, Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case queued
        /// `progress` is the fraction of `phase` done, from 0 to 1.
        case running(phase: TranscriptionPhase, progress: Double)
        case finished
        case failed(message: String)
        /// Cancelled while running: the work is stopping at its next chunk, and the item leaves the Queue once it has.
        case cancelled

        /// Finished or failed: done with, and kept only so the user sees how it went.
        public var isCompleted: Bool {
            switch self {
            case .finished, .failed: true
            case .queued, .running, .cancelled: false
            }
        }
    }

    public let id: UUID
    /// What the user recognizes the item by, such as the Original File's name.
    public let name: String
    public fileprivate(set) var state: State
}

/// The ordered list of pending File Transcriptions and Finalize passes. It runs one item at a time, in the order they
/// were enqueued, and hands each resulting Transcript to `deliver`.
@MainActor @Observable
public final class Queue {
    public typealias Report = @Sendable (TranscriptionPhase, Double) -> Void
    /// Produces the item's Transcript, calling `report` as it advances. It is cancelled when the user cancels the
    /// item and should stop at its next chunk boundary.
    public typealias Work = @Sendable (_ report: @escaping Report) async throws -> Transcript
    public typealias Deliver = @MainActor (Transcript) throws -> Void

    public private(set) var items: [QueueItem] = []

    @ObservationIgnored private var pending: [QueueItem.ID: (work: Work, deliver: Deliver)] = [:]
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private let deliver: Deliver

    /// `deliver` keeps a finished item's Transcript, typically in the Library. If it throws, the item fails.
    public init(deliver: @escaping Deliver) {
        self.deliver = deliver
    }

    /// `deliver`, when given, replaces the Queue's own for this item, as a re-Finalize does to carry corrections over.
    @discardableResult
    public func enqueue(_ name: String, work: @escaping Work, deliver: Deliver? = nil) -> QueueItem.ID {
        let item = QueueItem(id: UUID(), name: name, state: .queued)
        items.append(item)
        pending[item.id] = (work, deliver ?? self.deliver)
        startNext()
        return item.id
    }

    /// A queued item leaves the Queue at once. A running one stops at its next chunk boundary, and nothing it
    /// produced is delivered.
    public func cancel(_ id: QueueItem.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        switch items[index].state {
        case .queued:
            items.remove(at: index)
            pending[id] = nil
        case .running:
            items[index].state = .cancelled
            running?.cancel()
        case .finished, .failed, .cancelled:
            break
        }
    }

    /// Removes finished and failed items.
    public func clearCompleted() {
        items.removeAll { $0.state.isCompleted }
    }

    private func startNext() {
        guard running == nil, let index = items.firstIndex(where: { $0.state == .queued }) else { return }
        let id = items[index].id
        guard let (work, deliver) = pending.removeValue(forKey: id) else { return }
        items[index].state = .running(phase: .preparing, progress: 0)

        let report: Report = { [weak self] phase, progress in
            Task { @MainActor in self?.advance(id, phase: phase, progress: progress) }
        }
        running = Task { [weak self] in
            let result: Result<Transcript, any Error>
            do {
                result = .success(try await work(report))
            } catch {
                result = .failure(error)
            }
            self?.settle(id, with: result, deliver: deliver)
        }
    }

    /// Reports hop to the main actor separately and may arrive out of order, so progress only moves forward.
    private func advance(_ id: QueueItem.ID, phase: TranscriptionPhase, progress: Double) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              case .running(let currentPhase, let currentProgress) = items[index].state,
              (phase, progress) > (currentPhase, currentProgress)
        else { return }
        items[index].state = .running(phase: phase, progress: progress)
    }

    private func settle(_ id: QueueItem.ID, with result: Result<Transcript, any Error>, deliver: Deliver) {
        running = nil
        defer { startNext() }
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if items[index].state == .cancelled {
            items.remove(at: index)
            return
        }
        let state: QueueItem.State
        do {
            try deliver(try result.get())
            state = .finished
        } catch {
            state = .failed(message: error.localizedDescription)
        }
        // `deliver` may have changed `items`, so `index` is looked up again.
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].state = state }
    }
}
