import Foundation
import Observation

/// What the user is doing right now that needs the speech model to answer quickly: **Dictation** listening or
/// transcribing, a **Live Session** recording. The Queue yields while any of it is going on.
@MainActor @Observable
public final class InteractiveActivity {
    public enum Claim: Hashable, Sendable {
        case dictation
        case liveSession
    }

    /// Claims overlap, as a Dictation during a Live Session does; the activity is idle once all are released.
    public private(set) var claims: Set<Claim> = []

    @ObservationIgnored private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

    public init() {}

    public var isIdle: Bool { claims.isEmpty }

    /// Claiming what is already claimed changes nothing.
    public func claim(_ claim: Claim) {
        claims.insert(claim)
    }

    /// Releasing what isn't claimed changes nothing.
    public func release(_ claim: Claim) {
        guard claims.remove(claim) != nil, claims.isEmpty else { return }
        let resumed = waiters.values
        waiters = [:]
        for waiter in resumed { waiter.resume() }
    }

    /// Suspends until no claim is held. Throws `CancellationError` if the task is cancelled while waiting.
    public func waitUntilIdle() async throws {
        while !isIdle {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        waiters[id] = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor in self.cancelWaiter(id) }
            }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
}
