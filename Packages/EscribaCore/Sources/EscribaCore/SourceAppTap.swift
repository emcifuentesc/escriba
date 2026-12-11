@preconcurrency import AVFAudio
import CoreAudio
import Foundation

public enum SourceAppTapError: Error, Equatable {
    /// Core Audio refused a step of setting up the tap, with its status code.
    case coreAudio(step: String, status: OSStatus)
    case unsupportedFormat(String)
}

extension SourceAppTapError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .coreAudio(let step, let status): "Escriba couldn't start capturing the app's sound (\(step) failed with \(status))."
        case .unsupportedFormat(let format): "Escriba can't convert the app's sound from \(format)."
        }
    }
}

/// Captures a Source App's sound with a Core Audio process tap: a private, unmuted mono mixdown of the app's processes,
/// read through a private aggregate device and converted to 16 kHz mono. Other apps' sound never reaches it.
@MainActor
public final class SourceAppTap {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?

    /// Starts capturing at once. `onSamples` runs on Core Audio's I/O thread with each converted buffer.
    public init(_ app: SourceApp, onSamples: @escaping @Sendable ([Float]) -> Void) throws {
        do {
            try start(app, onSamples: onSamples)
        } catch {
            stop()
            throw error
        }
    }

    private func start(_ app: SourceApp, onSamples: @escaping @Sendable ([Float]) -> Void) throws {
        let description = CATapDescription(monoMixdownOfProcesses: app.processObjects)
        description.name = "Escriba Live Session: \(app.name)"
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check("AudioHardwareCreateProcessTap", AudioHardwareCreateProcessTap(description, &tap))

        guard var format: AudioStreamBasicDescription = CoreAudioProperty.value(tap, kAudioTapPropertyFormat),
              let tapFormat = AVAudioFormat(streamDescription: &format) else {
            throw SourceAppTapError.coreAudio(step: "reading the tap format", status: kAudioHardwareUnspecifiedError)
        }
        guard let resampler = MonoResampler(from: tapFormat) else {
            throw SourceAppTapError.unsupportedFormat(tapFormat.description)
        }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: description.name,
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true],
            ],
        ]
        try check("AudioHardwareCreateAggregateDevice", AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device))
        try check("AudioDeviceCreateIOProcIDWithBlock",
                  AudioDeviceCreateIOProcIDWithBlock(&ioProc, device, nil, Self.ioBlock(tapFormat, resampler, onSamples)))
        try check("AudioDeviceStart", AudioDeviceStart(device, ioProc))
    }

    /// Stops capturing; no samples arrive after it returns. Safe to call more than once.
    public func stop() {
        if device != kAudioObjectUnknown {
            if let ioProc {
                AudioDeviceStop(device, ioProc)
                AudioDeviceDestroyIOProcID(device, ioProc)
            }
            AudioHardwareDestroyAggregateDevice(device)
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
        }
        ioProc = nil
        device = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    /// Built outside the main actor so the block doesn't inherit its isolation; Core Audio's I/O thread calls it.
    private nonisolated static func ioBlock(
        _ format: AVAudioFormat,
        _ resampler: MonoResampler,
        _ onSamples: @escaping @Sendable ([Float]) -> Void
    ) -> AudioDeviceIOBlock {
        { _, input, _, _, _ in
            guard let pcm = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else { return }
            onSamples(resampler.convert(pcm))
        }
    }

    private func check(_ step: String, _ status: OSStatus) throws {
        guard status == noErr else { throw SourceAppTapError.coreAudio(step: step, status: status) }
    }
}
