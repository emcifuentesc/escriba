import Foundation
import Testing
@testable import EscribaCore

/// Runs only with a real bundle and files, which CI doesn't have:
/// `ESCRIBA_MODEL_FOLDER=/path/to/bundle ESCRIBA_QUEUE_FILES=/long.wav:/b.wav:/c.m4a swift test --filter QueueEngineTests`
/// Queues the files as File Transcriptions into a fresh Library, cancels the first (make it longer than one chunk)
/// once it is part way through Finalize, and checks that the rest land in the Library in order and the first doesn't.
@MainActor @Suite(.enabled(if: queueFiles() != nil, "needs ESCRIBA_MODEL_FOLDER and ESCRIBA_QUEUE_FILES"))
struct QueueEngineTests {
    @Test func cancellingTheRunningFileLeavesNoTranscriptAndTheRestRunInOrder() async throws {
        let (folder, files) = try #require(queueFiles())
        let transcriber = try await CohereMetalTranscriber(bundle: ModelBundle(folder: folder, origin: .customFolder))
        let diarizer = FluidAudioDiarizer()
        try await diarizer.prepare()
        let library = try Library(storeURL: URL.temporaryDirectory.appending(path: "escriba-queue-\(UUID().uuidString)/Library.store"))
        let started = ContinuousClock.now
        let queue = Queue(activity: InteractiveActivity()) { transcript in
            try library.save(transcript)
            print("Kept \(transcript.title) at \(ContinuousClock.now - started)")
        }

        let ids = files.map { url in
            queue.enqueue(url.lastPathComponent) { report, checkpoint in
                print("Started \(url.lastPathComponent) at \(ContinuousClock.now - started)")
                return try await FileTranscription(transcriber: transcriber, diarizer: diarizer).run(url, progress: { report(.finalizing, $0) }, checkpoint: checkpoint)
            }
        }
        while true {
            if case .running(.finalizing, let progress) = queue.items[0].state, progress > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(queue.items.filter { if case .running = $0.state { true } else { false } }.count == 1)
        print("Cancelling \(files[0].lastPathComponent) at \(queue.items[0].state), \(ContinuousClock.now - started)")
        queue.cancel(ids[0])
        #expect(queue.items[0].state == .cancelled)

        while !queue.items.allSatisfy({ $0.state.isCompleted }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Queue: \(queue.items.map { "\($0.name) \($0.state)" })")

        #expect(queue.items.map(\.id) == Array(ids.dropFirst()))
        #expect(queue.items.allSatisfy { $0.state == .finished })
        let kept = try library.transcripts().sorted { $0.createdAt < $1.createdAt }.map(\.title)
        #expect(kept == files.dropFirst().map { $0.deletingPathExtension().lastPathComponent })
    }
}

private func queueFiles() -> (folder: URL, files: [URL])? {
    let env = ProcessInfo.processInfo.environment
    guard let folder = env["ESCRIBA_MODEL_FOLDER"], let files = env["ESCRIBA_QUEUE_FILES"] else { return nil }
    return (URL(filePath: folder, directoryHint: .isDirectory), files.split(separator: ":").map { URL(filePath: String($0)) })
}
