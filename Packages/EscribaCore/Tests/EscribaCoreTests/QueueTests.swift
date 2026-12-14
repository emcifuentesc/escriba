import Foundation
import Observation
import Testing
@testable import EscribaCore

/// Each test waits for the Queue's state or the work's events rather than for a time, so a stalled CI runner only
/// slows it down. A test that never gets there is stopped by the time limit.
@MainActor @Suite(.timeLimit(.minutes(1))) struct QueueTests {
    let log = EventLog()
    let delivered = Delivered()
    let activity = InteractiveActivity()
    let queue: Queue

    init() {
        let delivered = delivered
        queue = Queue(activity: activity) { delivered.titles.append($0.title) }
    }

    @Test func runsItemsInOrderOneAtATime() async throws {
        for name in ["a", "b", "c"] {
            queue.enqueue(name, work: chunks(name, count: 3))
        }
        await waitUntil { queue.items.first?.state != .queued }
        #expect(queue.items.dropFirst().allSatisfy { $0.state == .queued })

        await waitUntil { queue.items.allSatisfy { $0.state == .finished } }

        #expect(delivered.titles == ["a", "b", "c"])
        #expect(await log.events.filter { !$0.contains("chunk") } == ["a start", "a end", "b start", "b end", "c start", "c end"])
    }

    @Test func anItemsOwnDeliveryReplacesTheQueuesForThatItemOnly() async throws {
        let refinalized = Delivered()
        queue.enqueue("a", work: chunks("a", count: 1)) { refinalized.titles.append($0.title) }
        queue.enqueue("b", work: chunks("b", count: 1))

        await waitUntil { queue.items.allSatisfy { $0.state == .finished } }

        #expect(refinalized.titles == ["a"])
        #expect(delivered.titles == ["b"])
    }

    @Test func cancellingAQueuedItemRemovesItAndNeverRunsIt() async throws {
        let gate = Gate()
        queue.enqueue("a", work: waiting("a", on: gate))
        let b = queue.enqueue("b", work: chunks("b", count: 1))
        queue.enqueue("c", work: chunks("c", count: 1))

        queue.cancel(b)
        #expect(queue.items.map(\.name) == ["a", "c"])

        await gate.open()
        await waitUntil { queue.items.allSatisfy { $0.state == .finished } }
        #expect(delivered.titles == ["a", "c"])
        #expect(await !log.events.contains("b start"))
    }

    @Test func cancellingTheRunningItemStopsItAtTheNextChunkAndDeliversNothing() async throws {
        let pacer = Pacer()
        let a = queue.enqueue("a", work: chunks("a", count: 1_000, pacedBy: pacer))
        queue.enqueue("b", work: chunks("b", count: 1))
        await pacer.allow(2)
        await log.waitFor("a chunk 2")

        queue.cancel(a)
        #expect(queue.items.first?.state == .cancelled)
        await pacer.allow(1_000)

        await waitUntil { queue.items.map(\.name) == ["b"] && queue.items.first?.state == .finished }
        #expect(delivered.titles == ["b"])
        #expect(await log.chunks(of: "a") == 2)
        let events = await log.events
        #expect(try #require(events.firstIndex(of: "a end")) < #require(events.firstIndex(of: "b start")))
    }

    @Test func aFailureDoesNotStopLaterItems() async throws {
        queue.enqueue("a") { _, _ in throw Broken() }
        queue.enqueue("b", work: chunks("b", count: 1))

        await waitUntil { queue.items.last?.state == .finished }
        #expect(queue.items.first?.state == .failed(message: Broken().localizedDescription))
        #expect(delivered.titles == ["b"])

        queue.clearCompleted()
        #expect(queue.items.isEmpty)
    }

    @Test func aTranscriptThatCantBeKeptFailsItsItem() async throws {
        let queue = Queue(activity: activity) { _ in throw Broken() }
        queue.enqueue("a", work: chunks("a", count: 1))

        await waitUntil { queue.items.first?.state == .failed(message: Broken().localizedDescription) }
    }

    @Test func reportsPhaseAndProgressAndNeverGoesBack() async throws {
        let gate = Gate()
        let report = ReportBox()
        queue.enqueue("a") { progress, _ in
            await MainActor.run { report.send = progress }
            await gate.wait()
            return Transcript(title: "a", language: .auto)
        }
        await waitUntil { report.send != nil }
        let send = try #require(report.send)

        send(.decoding, 0.5)
        await waitUntil { queue.items.first?.state == .running(phase: .decoding, progress: 0.5) }

        send(.decoding, 0.25)
        send(.finalizing, 0.1)
        await waitUntil { queue.items.first?.state == .running(phase: .finalizing, progress: 0.1) }
        send(.preparing, 1)
        await Task.yield()
        #expect(queue.items.first?.state == .running(phase: .finalizing, progress: 0.1))

        await gate.open()
        await waitUntil { queue.items.first?.state == .finished }
    }

    @Test func aClaimPausesTheRunningItemAtItsNextChunkAndReleasingResumesIt() async throws {
        let pacer = Pacer()
        queue.enqueue("a", work: chunks("a", count: 5, pacedBy: pacer))
        await pacer.allow(2)
        await waitUntil { queue.items.first?.state == .running(phase: .finalizing, progress: 0.4) }

        activity.claim(.dictation)
        await pacer.allow(1)
        await waitUntil { queue.items.first?.state == .paused(phase: .finalizing, progress: 0.4) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await log.chunks(of: "a") == 2)

        activity.release(.dictation)
        await waitUntil { queue.items.first?.state == .running(phase: .finalizing, progress: 0.6) }
        #expect(await log.chunks(of: "a") == 3)
        await pacer.allow(2)
        await waitUntil { queue.items.first?.state == .finished }
        #expect(delivered.titles == ["a"])
    }

    @Test func overlappingClaimsHoldTheItemUntilTheLastIsReleased() async throws {
        let pacer = Pacer()
        queue.enqueue("a", work: chunks("a", count: 5, pacedBy: pacer))
        await pacer.allow(1)
        await log.waitFor("a chunk 1")

        activity.claim(.liveSession)
        activity.claim(.dictation)
        await pacer.allow(4)
        await waitUntil { if case .paused = queue.items.first?.state { true } else { false } }

        activity.release(.dictation)
        activity.release(.dictation)
        activity.claim(.liveSession)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await log.chunks(of: "a") == 1)
        #expect({ if case .paused = queue.items.first?.state { true } else { false } }())

        activity.release(.liveSession)
        await waitUntil { queue.items.first?.state == .finished }
    }

    @Test func cancellingAPausedItemStopsItWithoutWaitingForTheClaimToEnd() async throws {
        let pacer = Pacer()
        let a = queue.enqueue("a", work: chunks("a", count: 5, pacedBy: pacer))
        queue.enqueue("b", work: chunks("b", count: 1))
        await pacer.allow(1)
        await log.waitFor("a chunk 1")
        activity.claim(.liveSession)
        await pacer.allow(4)
        await waitUntil { if case .paused = queue.items.first?.state { true } else { false } }

        queue.cancel(a)
        #expect(queue.items.first?.state == .cancelled)
        await log.waitFor("a end")
        await waitUntil { queue.items.map(\.name) == ["b"] }
        #expect(await log.chunks(of: "a") == 1)

        try await Task.sleep(for: .milliseconds(50))
        #expect(queue.items.first?.state == .queued)
        #expect(await !log.events.contains("b start"))

        activity.release(.liveSession)
        await waitUntil { queue.items.first?.state == .finished }
        #expect(delivered.titles == ["b"])
    }

    @Test func queuedItemsDontStartWhileAnythingIsClaimed() async throws {
        activity.claim(.dictation)
        queue.enqueue("a", work: chunks("a", count: 1))
        queue.enqueue("b", work: chunks("b", count: 1))

        try await Task.sleep(for: .milliseconds(50))
        #expect(queue.items.map(\.state) == [.queued, .queued])
        #expect(await log.events.isEmpty)

        activity.release(.dictation)
        await waitUntil { queue.items.allSatisfy { $0.state == .finished } }
        #expect(delivered.titles == ["a", "b"])
    }

    @Test func awaitingAnItemReturnsTheTranscriptItDelivered() async throws {
        let gate = Gate()
        queue.enqueue("a", work: waiting("a", on: gate))
        let b = queue.enqueue("b", work: chunks("b", count: 2))

        let result = Task { try await queue.result(of: b) }
        await Task.yield()
        await gate.open()

        #expect(try await result.value.title == "b")
        #expect(delivered.titles == ["a", "b"])
    }

    @Test func awaitingAFailedItemThrowsItsError() async throws {
        let a = queue.enqueue("a") { _, _ in throw Broken() }

        await #expect(throws: Broken.self) { try await queue.result(of: a) }
    }

    @Test func awaitingAnItemThatCantBeKeptThrowsTheKeepingError() async throws {
        let queue = Queue(activity: activity) { _ in throw Broken() }
        let a = queue.enqueue("a", work: chunks("a", count: 1))

        await #expect(throws: Broken.self) { try await queue.result(of: a) }
    }

    @Test func awaitingACancelledItemThrowsCancellation() async throws {
        let gate = Gate()
        queue.enqueue("a", work: waiting("a", on: gate))
        let b = queue.enqueue("b", work: chunks("b", count: 1))
        let pacer = Pacer()
        let c = queue.enqueue("c", work: chunks("c", count: 1_000, pacedBy: pacer))

        // Tasks made on the main actor start in order before the test resumes, so both are waiting by then.
        let queued = Task { try await queue.result(of: b) }
        let running = Task { try await queue.result(of: c) }
        await Task.yield()
        queue.cancel(b)
        await gate.open()
        await pacer.allow(1)
        await log.waitFor("c chunk 1")
        queue.cancel(c)
        await pacer.allow(1_000)

        await #expect(throws: CancellationError.self) { try await queued.value }
        await #expect(throws: CancellationError.self) { try await running.value }
    }

    @Test func awaitingAFinishedOrUnknownItemThrowsAtOnce() async throws {
        let a = queue.enqueue("a", work: chunks("a", count: 1))
        await waitUntil { queue.items.first?.state == .finished }

        await #expect(throws: QueueError.notPending) { try await queue.result(of: a) }
        await #expect(throws: QueueError.notPending) { try await queue.result(of: UUID()) }
    }

    /// Work that transcribes `count` chunks, awaiting the checkpoint and checking for cancellation between them as
    /// the Finalizer does. With a `pacer`, each chunk waits for the test to allow it first.
    private func chunks(_ name: String, count: Int, pacedBy pacer: Pacer? = nil) -> Queue.Work {
        { [log] report, checkpoint in
            await log.record("\(name) start")
            do {
                for chunk in 1...count {
                    await pacer?.next()
                    try await checkpoint()
                    try Task.checkCancellation()
                    await log.record("\(name) chunk \(chunk)")
                    report(.finalizing, Double(chunk) / Double(count))
                }
            } catch {
                await log.record("\(name) end")
                throw error
            }
            await log.record("\(name) end")
            return Transcript(title: name, language: .auto)
        }
    }

    private func waiting(_ name: String, on gate: Gate) -> Queue.Work {
        { [log] _, _ in
            await log.record("\(name) start")
            await gate.wait()
            return Transcript(title: name, language: .auto)
        }
    }
}

struct Broken: LocalizedError {
    var errorDescription: String? { "The file is broken." }
}

@MainActor final class Delivered {
    var titles: [String] = []
}

@MainActor @Observable final class ReportBox {
    var send: Queue.Report?
}

actor EventLog {
    private(set) var events: [String] = []
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    func record(_ event: String) {
        events.append(event)
        waiters.removeValue(forKey: event)?.forEach { $0.resume() }
    }

    func chunks(of name: String) -> Int { events.count { $0.hasPrefix("\(name) chunk") } }

    /// Returns once `event` has been recorded.
    func waitFor(_ event: String) async {
        if events.contains(event) { return }
        await withCheckedContinuation { waiters[event, default: []].append($0) }
    }
}

/// Lets work go a chunk at a time: each `next()` uses up one chunk the test allowed, or waits until it allows one.
actor Pacer {
    private var allowed = 0
    private var waiter: CheckedContinuation<Void, Never>?

    func next() async {
        guard allowed == 0 else {
            allowed -= 1
            return
        }
        await withCheckedContinuation { waiter = $0 }
    }

    func allow(_ chunks: Int) {
        allowed += chunks
        guard allowed > 0, let waiter else { return }
        self.waiter = nil
        allowed -= 1
        waiter.resume()
    }
}

actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}
