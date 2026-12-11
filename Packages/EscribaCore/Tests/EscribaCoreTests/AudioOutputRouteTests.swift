import CoreAudio
import Testing
@testable import EscribaCore

struct AudioOutputRouteTests {
    static let headphoneJack: UInt32 = 0x6864_706E

    @Test func theBuiltInSpeakersAreTheOnlyRouteThatWarns() {
        #expect(AudioOutputRoute(transportType: kAudioDeviceTransportTypeBuiltIn, dataSource: AudioOutputRoute.internalSpeakers) == .builtInSpeakers)
        #expect(AudioOutputRoute(transportType: kAudioDeviceTransportTypeBuiltIn, dataSource: nil) == .builtInSpeakers)
        #expect(AudioOutputRoute(transportType: kAudioDeviceTransportTypeBuiltIn, dataSource: Self.headphoneJack) == .other)
        #expect(AudioOutputRoute(transportType: kAudioDeviceTransportTypeBluetooth, dataSource: nil) == .other)
        #expect(AudioOutputRoute(transportType: kAudioDeviceTransportTypeUSB, dataSource: AudioOutputRoute.internalSpeakers) == .other)
        #expect(AudioOutputRoute(transportType: nil, dataSource: nil) == .other)
    }

    @Test func theCurrentRouteIsReadable() {
        print("Output route now: \(AudioOutputRoute.current())")
    }
}
