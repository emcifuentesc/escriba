import Foundation
import Testing
@testable import EscribaCore

@MainActor @Suite struct QueueTests {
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
        try await eventually { queue.items.first?.state != .queued }
        #expect(queue.items.dropFirst().allSatisfy { $0.state == .queued })

        try await eventually { queue.items.allSatisfy { $0.state == .finished } }

        #expect(delivered.titles == ["a", "b", "c"])
        #expect(await log.events.filter { !$0.contains("chunk") } == ["a start", "a end", "b start", "b end", "c start", "c end"])
    }

    @Test func anItemsOwnDeliveryReplacesTheQueuesForThatItemOnly() async throws {
        let refinalized = Delivered()
        queue.enqueue("a", work: chunks("a", count: 1)) { refinalized.titles.append($0.title) }
        queue.enqueue("b", work: chunks("b", count: 1))

        try await eventually { queue.items.allSatisfy { $0.state == .finished } }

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
        try await eventually { queue.items.allSatisfy { $0.state == .finished } }
        #expect(delivered.titles == ["a", "c"])
        #expect(await !log.events.contains("b start"))
    }

    @Test func cancellingTheRunningItemStopsItAtTheNextChunkAndDeliversNothing() async throws {
        let a = queue.enqueue("a", work: chunks("a", count: 1_000))
        queue.enqueue("b", work: chunks("b", count: 1))
        try await eventually { await log.events.contains("a chunk 2") }

        queue.cancel(a)
        #expect(queue.items.first?.state == .cancelled)
        let chunksAtCancel = await log.chunks(of: "a")

        try await eventually { queue.items.map(\.name) == ["b"] && queue.items.first?.state == .finished }
        #expect(delivered.titles == ["b"])
        #expect(await log.chunks(of: "a") <= chunksAtCancel + 1)
        let events = await log.events
        #expect(try #require(events.firstIndex(of: "a end")) < #require(events.firstIndex(of: "b start")))
    }

    @Test func aFailureDoesNotStopLaterItems() async throws {
        queue.enqueue("a") { _, _ in throw Broken() }
        queue.enqueue("b", work: chunks("b", count: 1))

        try await eventually { queue.items.last?.state == .finished }
        #expect(queue.items.first?.state == .failed(message: Broken().localizedDescription))
        #expect(delivered.titles == ["b"])

        queue.clearCompleted()
        #expect(queue.items.isEmpty)
    }

    @Test func aTranscriptThatCantBeKeptFailsItsItem() async throws {
        let queue = Queue(activity: activity) { _ in throw Broken() }
        queue.enqueue("a", work: chunks("a", count: 1))

        try await eventually { queue.items.first?.state == .failed(message: Broken().localizedDescription) }
    }

    @Test func reportsPhaseAndProgressAndNeverGoesBack() async throws {
        let gate = Gate()
        let report = ReportBox()
        queue.enqueue("a") { progress, _ in
            await MainActor.run { report.send = progress }
            await gate.wait()
            return Transcript(title: "a", language: .auto)
        }
        try await eventually { report.send != nil }
        let send = try #require(report.send)

        send(.decoding, 0.5)
        try await eventually { queue.items.first?.state == .running(phase: .decoding, progress: 0.5) }

        send(.decoding, 0.25)
        send(.finalizing, 0.1)
        try await eventually { queue.items.first?.state == .running(phase: .finalizing, progress: 0.1) }
        send(.preparing, 1)
        await Task.yield()
        #expect(queue.items.first?.state == .running(phase: .finalizing, progress: 0.1))

        await gate.open()
        try await eventually { queue.items.first?.state == .finished }
    }

    @Test func aClaimPausesTheRunningItemAtItsNextChunkAndReleasingResumesIt() async throws {
        queue.enqueue("a", work: chunks("a", count: 200))
        try await eventually { await log.chunks(of: "a") >= 2 }

        activity.claim(.dictation)
        try await eventually { if case .paused(.finalizing, _) = queue.items.first?.state { true } else { false } }
        let chunksAtPause = await log.chunks(of: "a")
        try await Task.sleep(for: .milliseconds(50))
        #expect(await log.chunks(of: "a") == chunksAtPause)

        activity.release(.dictation)
        try await eventually { await log.chunks(of: "a") > chunksAtPause }
        #expect({ if case .running = queue.items.first?.state { true } else { false } }())
        try await eventually { queue.items.first?.state == .finished }
        #expect(delivered.titles == ["a"])
    }

    @Test func overlappingClaimsHoldTheItemUntilTheLastIsReleased() async throws {
        queue.enqueue("a", work: chunks("a", count: 200))
        try await eventually { await log.chunks(of: "a") >= 1 }

        activity.claim(.liveSession)
        activity.claim(.dictation)
        try await eventually { if case .paused = queue.items.first?.state { true } else { false } }
        let chunksAtPause = await log.chunks(of: "a")

        activity.release(.dictation)
        activity.release(.dictation)
        activity.claim(.liveSession)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await log.chunks(of: "a") == chunksAtPause)
        #expect({ if case .paused = queue.items.first?.state { true } else { false } }())

        activity.release(.liveSession)
        try await eventually { queue.items.first?.state == .finished }
    }

    @Test func cancellingAPausedItemStopsItWithoutWaitingForTheClaimToEnd() async throws {
        let a = queue.enqueue("a", work: chunks("a", count: 200))
        queue.enqueue("b", work: chunks("b", count: 1))
        try await eventually { await log.chunks(of: "a") >= 1 }
        activity.claim(.liveSession)
        try await eventually { if case .paused = queue.items.first?.state { true } else { false } }
        let chunksAtPause = await log.chunks(of: "a")

        queue.cancel(a)
        #expect(queue.items.first?.state == .cancelled)
        try await eventually { await log.events.contains("a end") }
        #expect(queue.items.map(\.name) == ["b"])
        #expect(await log.chunks(of: "a") == chunksAtPause)

        try await Task.sleep(for: .milliseconds(50))
        #expect(queue.items.first?.state == .queued)
        #expect(await !log.events.contains("b start"))

        activity.release(.liveSession)
        try await eventually { queue.items.first?.state == .finished }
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
        try await eventually { queue.items.allSatisfy { $0.state == .finished } }
        #expect(delivered.titles == ["a", "b"])
    }

    /// Work that transcribes `count` chunks, awaiting the checkpoint and checking for cancellation between them as
    /// the Finalizer does.
    private func chunks(_ name: String, count: Int) -> Queue.Work {
        { [log] report, checkpoint in
            await log.record("\(name) start")
            do {
                for chunk in 1...count {
                    try await checkpoint()
                    try Task.checkCancellation()
                    try? await Task.sleep(for: .milliseconds(2))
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

    private func eventually(_ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while await !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("condition not met in time; items: \(queue.items)")
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

struct Broken: LocalizedError {
    var errorDescription: String? { "The file is broken." }
}

@MainActor final class Delivered {
    var titles: [String] = []
}

@MainActor final class ReportBox {
    var send: Queue.Report?
}

actor EventLog {
    private(set) var events: [String] = []

    func record(_ event: String) { events.append(event) }

    func chunks(of name: String) -> Int { events.count { $0.hasPrefix("\(name) chunk") } }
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
