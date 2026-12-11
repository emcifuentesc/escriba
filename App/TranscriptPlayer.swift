import AVFoundation
import EscribaCore
import Observation

/// Plays a Transcript's audio and tracks the word being spoken. AVPlayer takes audio and video containers alike.
@MainActor @Observable
final class TranscriptPlayer {
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval
    private(set) var isPlaying = false
    /// Only reassigned when the word changes, so views reading it redraw a few times a second, not on every tick.
    private(set) var currentWord: WordPosition?

    @ObservationIgnored private let player: AVPlayer
    @ObservationIgnored private var timeline: WordTimeline
    @ObservationIgnored private var timeObserver: Any?

    init(url: URL, transcript: Transcript) {
        player = AVPlayer(url: url)
        timeline = WordTimeline(transcript.utterances)
        duration = transcript.duration
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        Task { [weak self, asset = player.currentItem?.asset] in
            guard let seconds = try? await asset?.load(.duration).seconds, seconds.isFinite else { return }
            self?.duration = seconds
        }
    }

    isolated deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
    }

    func play(from time: TimeInterval) {
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    func togglePlayback() {
        if isPlaying {
            player.pause()
        } else {
            if currentTime >= duration - 0.05 { player.seek(to: .zero) }
            player.play()
        }
    }

    func pause() { player.pause() }

    /// For trial runs that play without sound.
    func mute() { player.isMuted = true }

    /// Corrections change which words have times, so the highlight follows the corrected Utterances.
    func follow(_ utterances: [Utterance]) {
        timeline = WordTimeline(utterances)
        tick(currentTime)
    }

    /// The periodic observer also fires when playback starts, stops or jumps.
    private func tick(_ seconds: TimeInterval) {
        guard seconds.isFinite else { return }
        currentTime = seconds
        let playing = player.timeControlStatus != .paused
        if playing != isPlaying { isPlaying = playing }
        let word = timeline.word(at: seconds)
        if word != currentWord { currentWord = word }
    }
}
