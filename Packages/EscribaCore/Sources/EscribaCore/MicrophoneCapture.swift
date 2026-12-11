@preconcurrency import AVFAudio
import Synchronization

/// Records the microphone between `start` and `stop`.
@MainActor
public protocol AudioCapture: AnyObject {
    func start() throws
    /// Ends the recording and returns it as 16 kHz mono samples.
    func stop() -> [Float]
}

/// Records the default input device with AVAudioEngine, converting each buffer to 16 kHz mono as it arrives
/// so `stop` has nothing left to do.
@MainActor
public final class MicrophoneCapture: AudioCapture {
    private let engine = AVAudioEngine()
    private let samples = SampleBuffer()

    public init() {}

    public func start() throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: inputFormat, to: SampleBuffer.format) else {
            throw MicrophoneCaptureError.unsupportedFormat(inputFormat.description)
        }
        samples.reset()
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat, block: samples.tap(converting: converter))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
    }

    public func stop() -> [Float] {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        return samples.take()
    }
}

public enum MicrophoneCaptureError: Error {
    case unsupportedFormat(String)
}

/// Written from the audio thread, read on the main actor.
private final class SampleBuffer: Sendable {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    private let samples = Mutex<[Float]>([])

    func reset() {
        samples.withLock { $0.removeAll(keepingCapacity: true) }
    }

    func take() -> [Float] {
        samples.withLock { taken in
            defer { taken = [] }
            return taken
        }
    }

    /// Built outside the main actor so the block doesn't inherit its isolation; the audio thread calls it.
    func tap(converting converter: AVAudioConverter) -> AVAudioNodeTapBlock {
        { pcm, _ in self.append(pcm, using: converter) }
    }

    private func append(_ pcm: AVAudioPCMBuffer, using converter: AVAudioConverter) {
        let ratio = Self.format.sampleRate / pcm.format.sampleRate
        let capacity = AVAudioFrameCount((Double(pcm.frameLength) * ratio).rounded(.up)) + 1
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else { return }
        nonisolated(unsafe) var supplied = false
        let status = converter.convert(to: output, error: nil) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return pcm
        }
        guard status != .error, let channel = output.floatChannelData?[0] else { return }
        let converted = UnsafeBufferPointer(start: channel, count: Int(output.frameLength))
        samples.withLock { $0.append(contentsOf: converted) }
    }
}
