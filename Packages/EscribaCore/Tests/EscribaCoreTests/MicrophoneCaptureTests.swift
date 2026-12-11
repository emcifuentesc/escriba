import Foundation
import Testing
@testable import EscribaCore

/// Records the real microphone, so it runs only on request and with microphone access:
/// `ESCRIBA_MIC_TEST=1 swift test --filter MicrophoneCapture`
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ESCRIBA_MIC_TEST"] != nil, "needs ESCRIBA_MIC_TEST and a microphone"), .serialized)
@MainActor
struct MicrophoneCaptureTests {
    @Test func recordsSixteenKilohertzMono() async throws {
        let capture = MicrophoneCapture()

        try capture.start()
        try await Task.sleep(for: .seconds(2))
        let samples = capture.stop()

        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1)))
        print("Captured \(samples.count) samples, RMS \(rms)")
        #expect((28_000...34_000).contains(samples.count))
        #expect(samples.allSatisfy { (-1...1).contains($0) })
    }

    @Test func secondRecordingStartsEmpty() async throws {
        let capture = MicrophoneCapture()
        try capture.start()
        try await Task.sleep(for: .seconds(1))
        _ = capture.stop()

        try capture.start()
        try await Task.sleep(for: .milliseconds(500))
        let samples = capture.stop()

        #expect((6_000...10_000).contains(samples.count))
    }
}
