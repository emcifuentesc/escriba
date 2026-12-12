import AVFoundation

/// The **Dictation** sounds from the macOS system sounds, played quietly: Tink when listening starts, Pop when it
/// ends, Basso when it fails. They play from a queue of their own: started on the main thread, the stop sound held
/// up the insertion by about 40 ms (GoldenDictationTests).
@MainActor
public final class SystemDictationSounds: DictationSounds {
    /// Quiet enough that the start sound's tail, picked up by the microphone, isn't transcribed (GoldenDictationTests).
    nonisolated static let volume: Float = 0.25

    public var isEnabled: Bool

    private let players: Players

    public init(isEnabled: Bool) {
        self.isEnabled = isEnabled
        players = Players()
    }

    public func play(_ sound: DictationSound) {
        guard isEnabled else { return }
        players.play(sound)
    }

    nonisolated static func url(of sound: DictationSound) -> URL {
        let name = switch sound {
        case .start: "Tink"
        case .stop: "Pop"
        case .failed: "Basso"
        }
        return URL(filePath: "/System/Library/Sounds/\(name).aiff")
    }
}

/// The players are only touched on `queue`.
private final class Players: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Escriba dictation sounds", qos: .userInitiated)
    private var players: [DictationSound: AVAudioPlayer] = [:]

    init() {
        queue.async { [self] in
            for sound in DictationSound.allCases {
                guard let player = try? AVAudioPlayer(contentsOf: SystemDictationSounds.url(of: sound)) else { continue }
                player.volume = SystemDictationSounds.volume
                player.prepareToPlay()
                players[sound] = player
            }
        }
    }

    func play(_ sound: DictationSound) {
        queue.async { [self] in
            guard let player = players[sound] else { return }
            player.currentTime = 0
            player.play()
        }
    }
}
