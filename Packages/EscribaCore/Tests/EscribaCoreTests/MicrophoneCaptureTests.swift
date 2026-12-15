import AVFAudio
import CoreAudio
import Foundation
import Synchronization
import Testing
@testable import EscribaCore

/// Records the real microphone, so it runs only on request and with microphone access:
/// `ESCRIBA_CAPTURE_TESTS=1 swift test --filter MicrophoneCapture`
@Suite(.enabled(if: GoldenAudio.captureTestsRequested, "needs ESCRIBA_CAPTURE_TESTS=1 and a microphone"), .serialized)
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

    @Test(arguments: [false, true])
    func recordsAfterSwitchingToAnInputWithAnotherSampleRate(whileRecording: Bool) async throws {
        let stream = MicrophoneStream()
        let count = Mutex(0)
        let restarts = Mutex(0)
        func start() throws {
            try stream.start(onRestart: { restarts.withLock { $0 += 1 } }) { samples in
                count.withLock { $0 += samples.count }
            }
        }
        try start()
        defer { stream.stop() }
        try await Task.sleep(for: .seconds(1))
        if !whileRecording { stream.stop() }

        let rate = stream.engine.inputNode.inputFormat(forBus: 0).sampleRate
        guard let other = try InputDevice.all().first(where: { $0.sampleRate != rate && !$0.isContinuityCamera }) else {
            try Test.cancel("needs an input device that doesn't run at \(rate) Hz")
        }
        try other.select(for: stream.engine)
        try await Task.sleep(for: .seconds(1))
        if !whileRecording { try start() }
        count.withLock { $0 = 0 }
        try await Task.sleep(for: .seconds(2))

        #expect(stream.engine.inputNode.inputFormat(forBus: 0).sampleRate == other.sampleRate)
        #expect((28_000...34_000).contains(count.withLock { $0 }))
        #expect(restarts.withLock { $0 > 0 } == whileRecording)
    }
}

/// An input device that a test selects for one engine, which leaves the Mac's default input alone.
private struct InputDevice {
    let id: AudioDeviceID
    let sampleRate: Double
    /// An iPhone, which chimes and lights up when something records it.
    let isContinuityCamera: Bool

    static func all() throws -> [InputDevice] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        return try ids(kAudioHardwarePropertyDevices, of: system)
            .filter { try !ids(kAudioDevicePropertyStreams, of: $0, scope: kAudioObjectPropertyScopeInput).isEmpty }
            .map { id in
                let transport: UInt32 = try value(kAudioDevicePropertyTransportType, of: id, initial: 0)
                return InputDevice(
                    id: id,
                    sampleRate: try value(kAudioDevicePropertyNominalSampleRate, of: id, initial: 0),
                    isContinuityCamera: [
                        kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless,
                    ].contains(transport)
                )
            }
    }

    @MainActor
    func select(for engine: AVAudioEngine) throws {
        var id = id
        try check(AudioUnitSetProperty(
            #require(engine.inputNode.audioUnit), kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
            &id, UInt32(MemoryLayout<AudioDeviceID>.size)
        ))
    }

    private static func ids(
        _ selector: AudioObjectPropertySelector, of object: AudioObjectID,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) throws -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size))
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids))
        return ids
    }

    private static func value<Value: BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector, of object: AudioObjectID, initial: Value
    ) throws -> Value {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        var value = initial
        var size = UInt32(MemoryLayout<Value>.size)
        try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value))
        return value
    }
}

private func check(_ status: OSStatus) throws {
    guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
}
