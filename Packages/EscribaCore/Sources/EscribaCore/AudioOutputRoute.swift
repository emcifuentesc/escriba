import CoreAudio

/// Where the Mac's sound comes out, as far as **Echo** goes: from the built-in speakers the microphone hears the
/// Source App; from headphones or any other device it mostly doesn't.
public enum AudioOutputRoute: Sendable, Equatable {
    case builtInSpeakers
    case other

    /// The built-in output's data source for its speakers ('ispk'), as opposed to the headphone jack ('hdpn').
    static let internalSpeakers: UInt32 = 0x6973_706B

    /// The default output device's route right now; `.other` if Core Audio can't say.
    public static func current() -> AudioOutputRoute {
        guard let device: AudioObjectID = CoreAudioProperty.value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice),
              device != kAudioObjectUnknown else { return .other }
        return AudioOutputRoute(
            transportType: CoreAudioProperty.value(device, kAudioDevicePropertyTransportType),
            dataSource: CoreAudioProperty.value(device, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput)
        )
    }

    /// A built-in device without a data source has only its speakers, as on a Mac without a headphone jack.
    init(transportType: UInt32?, dataSource: UInt32?) {
        let isSpeakers = dataSource == nil || dataSource == Self.internalSpeakers
        self = transportType == kAudioDeviceTransportTypeBuiltIn && isSpeakers ? .builtInSpeakers : .other
    }
}
