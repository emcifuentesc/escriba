import Foundation
import Testing
@testable import EscribaCore

@Suite struct ChipCheckTests {
    let defaults: UserDefaults

    init() {
        let suiteName = "EscribaCoreTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test func apple9OrLaterIsSupported() {
        let check = ChipCheck(gpuIsApple9OrLater: true, defaults: defaults)
        #expect(check.support == .supported)
    }

    @Test func olderChipIsUnsupported() {
        let check = ChipCheck(gpuIsApple9OrLater: false, defaults: defaults)
        #expect(check.support == .unsupported)
    }

    @Test func tryAnywayOverridesUnsupportedAndPersists() {
        ChipCheck(gpuIsApple9OrLater: false, defaults: defaults).tryAnyway()

        let nextLaunch = ChipCheck(gpuIsApple9OrLater: false, defaults: defaults)
        #expect(nextLaunch.support == .unsupportedOverridden)
    }

    @Test func tryAnywayDoesNotChangeSupportedChip() {
        let check = ChipCheck(gpuIsApple9OrLater: true, defaults: defaults)
        check.tryAnyway()
        #expect(check.support == .supported)
    }
}
