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
        /// Started, then held at a chunk boundary while Dictation or a Live Session is going on.
        case paused(phase: TranscriptionPhase, progress: Double)
        case finished
        case failed(message: String)
        /// Cancelled while running: the work is stopping at its next chunk, and the item leaves the Queue once it has.
        case cancelled

        /// Finished or failed: done with, and kept only so the user sees how it went.
        public var isCompleted: Bool {
            switch self {
            case .finished, .failed: true
            case .queued, .running, .paused, .cancelled: false
            }
        }
    }

    public let id: UUID
    /// What the user recognizes the item by, such as the Original File's name.
    public let name: String
    public fileprivate(set) var state: State
}

/// The ordered list of pending File Transcriptions and Finalize passes. It runs one item at a time, in the order they
/// were enqueued, and hands each resulting Transcript to `deliver`. It yields to `activity`: while anything is claimed,
/// no item starts and the running one pauses at its next chunk boundary.
@MainActor @Observable
public final class Queue {
    public typealias Report = @Sendable (TranscriptionPhase, Double) -> Void
    /// Returns at once while the Queue isn't yielding, and otherwise once it stops. Throws if the item is cancelled.
    public typealias Checkpoint = @Sendable () async throws -> Void
    /// Produces the item's Transcript, calling `report` as it advances and awaiting `checkpoint` at each chunk
    /// boundary. It is cancelled when the user cancels the item and should stop at its next chunk boundary.
    public typealias Work = @Sendable (_ report: @escaping Report, _ checkpoint: @escaping Checkpoint) async throws -> Transcript
    public typealias Deliver = @MainActor (Transcript) throws -> Void

    public private(set) var items: [QueueItem] = []

    @ObservationIgnored private var pending: [QueueItem.ID: (work: Work, deliver: Deliver)] = [:]
    @ObservationIgnored private var waiters: [QueueItem.ID: [CheckedContinuation<Transcript, any Error>]] = [:]
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private let deliver: Deliver
    public let activity: InteractiveActivity

    /// `deliver` keeps a finished item's Transcript, typically in the Library. If it throws, the item fails.
    public init(activity: InteractiveActivity, deliver: @escaping Deliver) {
        self.activity = activity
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

    /// Waits for a queued or running item and returns the Transcript it delivered. Throws the error it failed with,
    /// `CancellationError` if it is cancelled, and `QueueError.notPending` if it already finished or isn't in the Queue.
    public func result(of id: QueueItem.ID) async throws -> Transcript {
        guard let item = items.first(where: { $0.id == id }), !item.state.isCompleted, item.state != .cancelled else {
            throw QueueError.notPending
        }
        return try await withCheckedThrowingContinuation { waiters[id, default: []].append($0) }
    }

    private func resumeWaiters(of id: QueueItem.ID, with result: Result<Transcript, any Error>) {
        for waiter in waiters.removeValue(forKey: id) ?? [] { waiter.resume(with: result) }
    }

    /// A queued item leaves the Queue at once. A running one stops at its next chunk boundary, and nothing it
    /// produced is delivered.
    public func cancel(_ id: QueueItem.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        switch items[index].state {
        case .queued:
            items.remove(at: index)
            pending[id] = nil
            resumeWaiters(of: id, with: .failure(CancellationError()))
        case .running, .paused:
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

    /// The one place an item starts. It waits for the activity to go idle first, then takes whichever item is
    /// first by then, since the user may have cancelled some meanwhile.
    private func startNext() {
        guard running == nil, items.contains(where: { $0.state == .queued }) else { return }
        running = Task { [weak self, activity] in
            // Nothing cancels this task until an item is running, so the wait only ends when the activity is idle.
            try? await activity.waitUntilIdle()
            guard let self else { return }
            guard let index = items.firstIndex(where: { $0.state == .queued }),
                  let (work, deliver) = pending.removeValue(forKey: items[index].id)
            else {
                running = nil
                return
            }
            let id = items[index].id
            items[index].state = .running(phase: .preparing, progress: 0)

            let report: Report = { [weak self] phase, progress in
                Task { @MainActor in self?.advance(id, phase: phase, progress: progress) }
            }
            let checkpoint: Checkpoint = { [weak self] in try await self?.yield(id) }
            let result: Result<Transcript, any Error>
            do {
                result = .success(try await work(report, checkpoint))
            } catch {
                result = .failure(error)
            }
            settle(id, with: result, deliver: deliver)
        }
    }

    /// Holds the running item at a chunk boundary until nothing is claimed, showing it as paused meanwhile.
    private func yield(_ id: QueueItem.ID) async throws {
        guard !activity.isIdle else { return }
        setPaused(true, id)
        defer { setPaused(false, id) }
        try await activity.waitUntilIdle()
    }

    private func setPaused(_ isPaused: Bool, _ id: QueueItem.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        switch items[index].state {
        case .running(let phase, let progress) where isPaused:
            items[index].state = .paused(phase: phase, progress: progress)
        case .paused(let phase, let progress) where !isPaused:
            items[index].state = .running(phase: phase, progress: progress)
        default:
            break
        }
    }

    /// Reports hop to the main actor separately and may arrive out of order, so progress only moves forward. A paused
    /// item still advances, since diarization goes on while transcription waits.
    private func advance(_ id: QueueItem.ID, phase: TranscriptionPhase, progress: Double) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        switch items[index].state {
        case .running(let currentPhase, let currentProgress) where (phase, progress) > (currentPhase, currentProgress):
            items[index].state = .running(phase: phase, progress: progress)
        case .paused(let currentPhase, let currentProgress) where (phase, progress) > (currentPhase, currentProgress):
            items[index].state = .paused(phase: phase, progress: progress)
        default:
            break
        }
    }

    private func settle(_ id: QueueItem.ID, with result: Result<Transcript, any Error>, deliver: Deliver) {
        running = nil
        defer { startNext() }
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if items[index].state == .cancelled {
            items.remove(at: index)
            resumeWaiters(of: id, with: .failure(CancellationError()))
            return
        }
        let state: QueueItem.State
        do {
            let transcript = try result.get()
            try deliver(transcript)
            state = .finished
            resumeWaiters(of: id, with: .success(transcript))
        } catch {
            state = .failed(message: error.localizedDescription)
            resumeWaiters(of: id, with: .failure(error))
        }
        // `deliver` may have changed `items`, so `index` is looked up again.
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].state = state }
    }
}

public enum QueueError: LocalizedError {
    case notPending

    public var errorDescription: String? {
        switch self {
        case .notPending: "That File Transcription is no longer in the Queue."
        }
    }
}
