import Foundation
import Testing
@testable import EscribaCore

@Suite struct TrackFileTests {
    let url = URL.temporaryDirectory.appending(path: "EscribaCoreTests-\(UUID().uuidString).caf")

    static func ramp(_ count: Int) -> [Float] {
        (0..<count).map { Float($0 % 200 - 100) / 100 }
    }

    static func fileSize(_ url: URL) throws -> Int {
        try FileManager.default.attributesOfItem(atPath: url.path)[.size] as! Int
    }

    @Test func headerDescribesSixteenKilohertzMonoSixteenBitWithAnOpenDataChunk() throws {
        _ = try TrackFileWriter(url: url)

        let data = try Data(contentsOf: url)
        #expect(data.count == CAF.dataSizeOffset + 8 + 4)
        #expect(data.prefix(4) == Data("caff".utf8))
        #expect(data[CAF.dataSizeOffset - 4..<CAF.dataSizeOffset] == Data("data".utf8))
        #expect(data[CAF.dataSizeOffset..<CAF.dataSizeOffset + 8] == Data(repeating: 0xFF, count: 8))
    }

    @Test func samplesReachTheDiskInWholeFlushesBeforeClose() throws {
        let writer = try TrackFileWriter(url: url, flushLength: 1_000)
        let header = try Self.fileSize(url)

        try writer.append(Self.ramp(600))
        #expect(try Self.fileSize(url) == header)

        try writer.append(Self.ramp(1_900))
        #expect(try Self.fileSize(url) == header + 2_000 * 2)

        try writer.close()
        #expect(try Self.fileSize(url) == header + 2_500 * 2)
    }

    @Test func aClosedTrackDecodesToTheSamplesWritten() async throws {
        let samples = Self.ramp(40_000)
        let writer = try TrackFileWriter(url: url, flushLength: 3_000)
        for start in stride(from: 0, to: samples.count, by: 512) {
            try writer.append(Array(samples[start..<min(start + 512, samples.count)]))
        }
        try writer.close()

        let track = try await AudioDecoder.decode(url)

        #expect(track.samples.count == samples.count)
        #expect(zip(track.samples, samples).allSatisfy { abs($0 - $1) <= 1.0 / 16_000 })
    }

    /// What a crash leaves behind: flushed samples and a data chunk whose size was never written.
    @Test func anUnclosedTrackStillDecodesUpToTheLastFlush() async throws {
        let writer = try TrackFileWriter(url: url, flushLength: 16_000)
        try writer.append(Self.ramp(40_000))

        let track = try await AudioDecoder.decode(url)

        #expect(track.samples.count == 32_000)
        withExtendedLifetime(writer) {}
    }

    @Test func loudSamplesAreClipped() async throws {
        let writer = try TrackFileWriter(url: url, flushLength: 4)
        try writer.append([2, -3, 0.5, 0])
        try writer.close()

        let track = try await AudioDecoder.decode(url)

        #expect(track.samples.map { ($0 * 100).rounded() / 100 } == [1, -1, 0.5, 0])
    }

    @Test func theRecorderWritesEverythingAppendedBeforeFinish() async throws {
        let recorder = try TrackRecorder(url: url)
        for _ in 0..<50 {
            recorder.append(Self.ramp(441))
        }
        try await recorder.finish()

        #expect(try await AudioDecoder.decode(url).samples.count == 50 * 441)
    }
}
