import Foundation
import Observation
import Testing

/// Suspends until `condition` holds, checking it again whenever an observable property it read changes. There is no
/// deadline: a shared CI runner can stall for seconds, so a hang is left to the suite's time limit.
@MainActor func waitUntil(_ condition: @MainActor () -> Bool) async {
    while !condition() {
        await withCheckedContinuation { continuation in
            withObservationTracking { _ = condition() } onChange: { continuation.resume() }
        }
    }
}

extension Trait where Self == ConditionTrait {
    /// For a wall-clock budget. A shared CI runner stalls and slows down unpredictably, so such a budget only holds on
    /// a machine we know, and is checked there.
    static var timedLocallyOnly: Self {
        .disabled(if: ProcessInfo.processInfo.environment["CI"] != nil, "wall-clock budgets don't hold on shared CI runners")
    }
}
