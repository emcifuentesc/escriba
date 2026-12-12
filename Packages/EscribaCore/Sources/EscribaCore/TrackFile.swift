import Foundation
import Synchronization

/// Writes one Live Session track to a CAF file while it is recorded: 16 kHz mono, 16-bit little-endian PCM.
/// The data chunk's size stays "unknown" (-1) until `close`, which CAF readers take as "to the end of the file", so a
/// file cut short by a crash or power loss is still valid and loses only the samples not yet flushed.
public final class TrackFileWriter {
    /// One second of audio. Samples are written in whole multiples of this and each write is synced to the disk, so a
    /// crash or power loss loses about this much.
    public static let defaultFlushLength = Int(AudioTrack.sampleRate)

    private let handle: FileHandle
    private let flushLength: Int
    private var pending: [Float] = []
    private var writtenBytes: Int64 = 0

    /// Every sample appended so far, written or pending.
    public var sampleCount: Int { Int(writtenBytes) / 2 + pending.count }

    public init(url: URL, flushLength: Int = TrackFileWriter.defaultFlushLength) throws {
        precondition(flushLength > 0)
        guard FileManager.default.createFile(atPath: url.path, contents: CAF.header) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        self.flushLength = flushLength
        pending.reserveCapacity(flushLength * 2)
    }

    /// `samples` are 16 kHz mono in [-1, 1]; louder samples are clipped.
    public func append(_ samples: [Float]) throws {
        pending += samples
        let whole = pending.count - pending.count % flushLength
        guard whole > 0 else { return }
        try write(pending[..<whole])
        pending.removeFirst(whole)
    }

    /// Writes what is left and records the data size, after which the file is like any other CAF.
    public func close() throws {
        try write(pending[...])
        pending = []
        try handle.seek(toOffset: UInt64(CAF.dataSizeOffset))
        try handle.write(contentsOf: CAF.bigEndian(CAF.editCountSize + writtenBytes))
        try handle.close()
    }

    private func write(_ samples: ArraySlice<Float>) throws {
        guard !samples.isEmpty else { return }
        let data = CAF.pcm(samples)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        writtenBytes += Int64(data.count)
    }
}

/// The parts of Apple's Core Audio Format that a 16 kHz mono 16-bit track needs.
enum CAF {
    static let editCountSize: Int64 = 4
    /// File header (8), then the desc chunk (12 + 32), then the data chunk's type (4).
    static let dataSizeOffset = 8 + 12 + 32 + 4

    static let header: Data = {
        var data = Data()
        data += Data("caff".utf8) + bigEndian(UInt16(1)) + bigEndian(UInt16(0))
        data += Data("desc".utf8) + bigEndian(Int64(32))
        data += bigEndian(AudioTrack.sampleRate.bitPattern)
        data += Data("lpcm".utf8)
        data += bigEndian(UInt32(2)) // kCAFLinearPCMFormatFlagIsLittleEndian
        data += bigEndian(UInt32(2)) // bytes per packet
        data += bigEndian(UInt32(1)) // frames per packet
        data += bigEndian(UInt32(1)) // channels
        data += bigEndian(UInt32(16)) // bits per channel
        data += Data("data".utf8) + bigEndian(Int64(-1))
        data += bigEndian(UInt32(0)) // edit count
        return data
    }()

    /// Missing, or no longer than the header `TrackFileWriter` starts every track with. AVFoundation won't open a CAF
    /// with no samples.
    static func holdsNoSamples(_ url: URL) -> Bool {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return true }
        return size <= header.count
    }

    static func pcm(_ samples: ArraySlice<Float>) -> Data {
        var data = Data(count: samples.count * 2)
        data.withUnsafeMutableBytes { bytes in
            for (offset, sample) in samples.enumerated() {
                let value = Int16((min(max(sample, -1), 1) * Float(Int16.max)).rounded())
                bytes.storeBytes(of: value.littleEndian, toByteOffset: offset * 2, as: Int16.self)
            }
        }
        return data
    }

    static func bigEndian<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
}

/// Places one Live Session source's samples on the timeline both tracks share, which starts when the sources are
/// started. Each source delivers its first samples some time after that, and how long differs by source and device: a
/// Source App tap has started 1.4 s after the microphone. Silence in front of the first samples makes up the
/// difference, so a moment is at the same position in both tracks and EchoFilter can match their words by time.
final class TrackTimeline: Sendable {
    private let start: ContinuousClock.Instant
    private let placedFirst = Mutex(false)

    init(startingAt start: ContinuousClock.Instant) {
        self.start = start
    }

    /// `samples`, as they arrived at `arrival`, placed on the shared timeline.
    func place(_ samples: [Float], arrivedAt arrival: ContinuousClock.Instant) -> [Float] {
        guard !samples.isEmpty else { return samples }
        let isFirst = placedFirst.withLock { placed in
            defer { placed = true }
            return !placed
        }
        guard isFirst else { return samples }
        let missed = Int(((arrival - start).timeInterval * AudioTrack.sampleRate).rounded()) - samples.count
        return missed > 0 ? [Float](repeating: 0, count: missed) + samples : samples
    }
}

/// Takes a track's samples from a real-time audio thread and writes them to its file on a queue of its own, so neither
/// the audio thread nor the cooperative pool waits on the disk.
public final class TrackRecorder: Sendable {
    public let url: URL
    private let queue: DispatchQueue
    private nonisolated(unsafe) let writer: TrackFileWriter
    private let failure = Mutex<(any Error)?>(nil)

    /// Recorders given the same `queue` write in the order their samples were appended, across all of them.
    public init(url: URL, queue: DispatchQueue? = nil) throws {
        self.url = url
        writer = try TrackFileWriter(url: url)
        self.queue = queue ?? DispatchQueue(label: "TrackRecorder.\(url.lastPathComponent)", qos: .userInitiated)
    }

    public func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        queue.async { [self] in write(samples) }
    }

    /// Once everything already appended is written, pads the shorter `recorders` with silence so they all end on the
    /// same sample. They must share a queue.
    public static func alignEnds(_ recorders: [TrackRecorder]) {
        guard let queue = recorders.first?.queue else { return }
        precondition(recorders.allSatisfy { $0.queue === queue })
        queue.async {
            let end = recorders.map(\.writer.sampleCount).max() ?? 0
            for recorder in recorders where recorder.writer.sampleCount < end {
                recorder.write([Float](repeating: 0, count: end - recorder.writer.sampleCount))
            }
        }
    }

    private func write(_ samples: [Float]) {
        guard failure.withLock({ $0 == nil }) else { return }
        do {
            try writer.append(samples)
        } catch {
            failure.withLock { $0 = error }
        }
    }

    /// Waits for every appended sample to reach the file, then closes it. Throws the first write failure, if any.
    public func finish() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                continuation.resume(with: Result {
                    if let error = failure.withLock({ $0 }) { throw error }
                    try writer.close()
                })
            }
        }
    }
}
