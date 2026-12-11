import Foundation

/// Where a Transcript's audio can be played from, for playback and re-Finalize alike. `Library.audioSource(for:)`
/// resolves it.
public enum AudioSource: Equatable, Sendable {
    case available(URL)
    /// The Original File was deleted. The text stays readable; playback and re-Finalize can't run.
    case missing
}
