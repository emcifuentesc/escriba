@preconcurrency import AVFAudio
import os
import Synchronization

/// Records the microphone between `start` and `stop`.
@MainActor
public protocol AudioCapture: AnyObject {
    func start() throws
    /// Ends the recording and returns it as 16 kHz mono samples.
    func stop() -> [Float]
}

/// Records the default input device into memory, for Dictation.
@MainActor
public final class MicrophoneCapture: AudioCapture {
    private let stream = MicrophoneStream()
    private let samples = SampleBuffer()

    public init() {}

    public func start() throws {
        samples.reset()
        try stream.start { [samples] in samples.append($0) }
    }

    public func stop() -> [Float] {
        stream.stop()
        return samples.take()
    }
}

/// The default input device with AVAudioEngine, converted to 16 kHz mono buffer by buffer as it arrives.
///
/// AVAudioEngine stops itself when the input device's configuration changes, as when another input becomes the default
/// or Bluetooth headphones switch profiles, and doesn't start again. The stream then starts it again on whatever the
/// default input is now, in its new format.
@MainActor
public final class MicrophoneStream {
    /// How long a running stream may go without a buffer before it counts as stalled.
    public static let stallAfter: Duration = .seconds(2)

    let engine = AVAudioEngine()
    private let voiceProcessing: Bool
    private let liveness = Liveness()
    private var running: (onSamples: @Sendable ([Float]) -> Void, onRestart: @MainActor () -> Void)?
    private var configurationChanges: (any NSObjectProtocol)?

    /// With `voiceProcessing`, Apple's voice processing cancels the echo of what the Mac plays from the microphone,
    /// with as little ducking of other apps' sound as it allows. Where it can't be turned on, the microphone records
    /// without it. A Live Session doesn't use it: it takes a second to start and still ducks the Source App's sound,
    /// by 10 dB or more in its own track (`Golden.LiveSessionCapture.voiceProcessingAndTheSourceAppTap`).
    public init(voiceProcessing: Bool = false) {
        self.voiceProcessing = voiceProcessing
    }

    /// `onSamples` runs on the audio thread with each converted buffer. `onRestart` runs after the stream starts again
    /// on a changed input device, which leaves a gap of a few buffers.
    public func start(
        onRestart: @escaping @MainActor () -> Void = {},
        onSamples: @escaping @Sendable ([Float]) -> Void
    ) throws {
        liveness.heard(at: .now)
        try startEngine(onSamples)
        running = (onSamples, onRestart)
        configurationChanges = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart(because: "the input device changed") }
        }
    }

    /// Whether the stream is running yet hasn't delivered a buffer for `stallAfter`.
    public var isStalled: Bool {
        running != nil && liveness.silence(at: .now) > Self.stallAfter
    }

    /// Stops the engine and starts it again on the current default input. Does nothing unless running.
    public func restart(because reason: String) {
        guard let running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        do {
            try startEngine(running.onSamples)
            Self.log.info("Restarted the microphone because \(reason, privacy: .public)")
        } catch {
            Self.log.error("Can't restart the microphone after \(reason, privacy: .public): \(error, privacy: .public)")
        }
        running.onRestart()
    }

    private func startEngine(_ onSamples: @escaping @Sendable ([Float]) -> Void) throws {
        let input = engine.inputNode
        if voiceProcessing, !input.isVoiceProcessingEnabled {
            do {
                try input.setVoiceProcessingEnabled(true)
                input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
            } catch {
                Self.log.error("Recording the microphone without voice processing: \(error, privacy: .public)")
            }
        }
        // The output format keeps the old sample rate after the input device changes, and installTap raises an
        // exception, which Swift can't catch, on a tap that doesn't match the device.
        let inputFormat = input.inputFormat(forBus: 0)
        guard let resampler = MonoResampler(from: inputFormat) else {
            throw MicrophoneCaptureError.unsupportedFormat(inputFormat.description)
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat, block: Self.tap(resampler, liveness, onSamples))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
    }

    public func stop() {
        if let configurationChanges { NotificationCenter.default.removeObserver(configurationChanges) }
        configurationChanges = nil
        running = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "microphone")

    /// Built outside the main actor so the block doesn't inherit its isolation; the audio thread calls it.
    private nonisolated static func tap(
        _ resampler: MonoResampler,
        _ liveness: Liveness,
        _ onSamples: @escaping @Sendable ([Float]) -> Void
    ) -> AVAudioNodeTapBlock {
        { pcm, _ in
            liveness.heard(at: .now)
            onSamples(resampler.convert(pcm))
        }
    }
}

/// When a stream last delivered a buffer, or started, written from the audio thread.
final class Liveness: Sendable {
    private let lastHeard = Mutex<ContinuousClock.Instant>(.now)

    func heard(at now: ContinuousClock.Instant) {
        lastHeard.withLock { $0 = now }
    }

    func silence(at now: ContinuousClock.Instant) -> Duration {
        now - lastHeard.withLock { $0 }
    }
}

public enum MicrophoneCaptureError: Error {
    case unsupportedFormat(String)
}

/// Written from the audio thread, read on the main actor.
private final class SampleBuffer: Sendable {
    private let samples = Mutex<[Float]>([])

    func reset() {
        samples.withLock { $0.removeAll(keepingCapacity: true) }
    }

    func append(_ converted: [Float]) {
        samples.withLock { $0.append(contentsOf: converted) }
    }

    func take() -> [Float] {
        samples.withLock { taken in
            defer { taken = [] }
            return taken
        }
    }
}

/// Converts a stream of buffers in one format to 16 kHz mono, mixing channels down. It keeps the converter's state
/// between buffers, so it serves one stream, called from one thread at a time.
final class MonoResampler: @unchecked Sendable {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioTrack.sampleRate, channels: 1, interleaved: false)!

    private let converter: AVAudioConverter

    init?(from format: AVAudioFormat) {
        guard let converter = AVAudioConverter(from: format, to: Self.format) else { return nil }
        converter.downmix = true
        self.converter = converter
    }

    func convert(_ pcm: AVAudioPCMBuffer) -> [Float] {
        let ratio = Self.format.sampleRate / pcm.format.sampleRate
        let capacity = AVAudioFrameCount((Double(pcm.frameLength) * ratio).rounded(.up)) + 1
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else { return [] }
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
        guard status != .error, let channel = output.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}
