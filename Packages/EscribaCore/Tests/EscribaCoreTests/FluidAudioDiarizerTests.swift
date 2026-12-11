import Foundation
import Testing
@testable import EscribaCore

@Suite struct FluidAudioDiarizerPinTests {
    /// Bumping FluidAudio may move its diarization models to another revision. Check the new models, then update this.
    @Test func modelsComeFromThePinnedRevision() {
        #expect(FluidAudioDiarizer.modelRevision == "df2625ac79a7ac6b65ad868fee6d80f320da4232")
    }
}
