import Foundation
import Observation
import Testing
@testable import EscribaCore

@MainActor
final class FakePermissionProvider: PermissionProvider {
    var statuses: [Permission: PermissionStatus]
    var statusAfterRequest: PermissionStatus = .granted
    private(set) var requested: [Permission] = []

    init(_ statuses: [Permission: PermissionStatus] = [:]) {
        self.statuses = statuses
    }

    func status(of permission: Permission) -> PermissionStatus {
        statuses[permission] ?? .notDetermined
    }

    func request(_ permission: Permission) async -> PermissionStatus {
        requested.append(permission)
        statuses[permission] = statusAfterRequest
        return statusAfterRequest
    }
}

@Suite struct PermissionMappingTests {
    @Test func featuresRequireThePermissionsThatEnableThem() {
        #expect(Feature.dictation.requiredPermissions == [.microphone, .accessibility])
        #expect(Feature.liveSession.requiredPermissions == [.microphone, .systemAudio])
    }

    @Test func eachPermissionDeepLinksToItsPrivacyPane() {
        #expect(Permission.microphone.settingsURL.query == "Privacy_Microphone")
        #expect(Permission.systemAudio.settingsURL.query == "Privacy_AudioCapture")
        #expect(Permission.accessibility.settingsURL.query == "Privacy_Accessibility")
    }

    @Test func accessibilityIsDeniedOnlyAfterPrompting() {
        #expect(PermissionStatus(accessibilityTrusted: true, prompted: false) == .granted)
        #expect(PermissionStatus(accessibilityTrusted: false, prompted: false) == .notDetermined)
        #expect(PermissionStatus(accessibilityTrusted: false, prompted: true) == .denied)
    }

    @Test func tccPreflightResults() {
        #expect(PermissionStatus(tccPreflightResult: 0) == .granted)
        #expect(PermissionStatus(tccPreflightResult: 1) == .denied)
        #expect(PermissionStatus(tccPreflightResult: 2) == .notDetermined)
    }
}

private final class ChangeCount: @unchecked Sendable {
    private(set) var value = 0
    func add() { value += 1 }
}

@MainActor
@Suite struct PermissionCenterTests {
    let defaults: UserDefaults

    init() {
        let suiteName = "EscribaCoreTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test func requestStoresTheProvidersAnswer() async {
        let provider = FakePermissionProvider()
        provider.statusAfterRequest = .denied
        let center = PermissionCenter(provider: provider, defaults: defaults)

        await center.request(.microphone)

        #expect(provider.requested == [.microphone])
        #expect(center.status(of: .microphone) == .denied)
    }

    @Test func refreshPicksUpChangesMadeInSystemSettings() {
        let provider = FakePermissionProvider([.accessibility: .denied])
        let center = PermissionCenter(provider: provider, defaults: defaults)

        provider.statuses[.accessibility] = .granted
        #expect(center.status(of: .accessibility) == .denied)

        center.refresh()
        #expect(center.status(of: .accessibility) == .granted)
    }

    @Test func featureListsOnlyItsMissingPermissions() {
        let provider = FakePermissionProvider([.microphone: .granted, .systemAudio: .denied])
        let center = PermissionCenter(provider: provider, defaults: defaults)

        #expect(center.missingPermissions(for: .liveSession) == [.systemAudio])
        #expect(center.missingPermissions(for: .dictation) == [.accessibility])
    }

    @Test func setupOpensOnFirstLaunchOnly() {
        let center = PermissionCenter(provider: FakePermissionProvider(), defaults: defaults)
        #expect(center.needsSetupOnLaunch)

        center.markSetupSeen()

        let nextLaunch = PermissionCenter(provider: FakePermissionProvider(), defaults: defaults)
        #expect(!nextLaunch.needsSetupOnLaunch)
    }

    @Test func refreshLeavesObserversAloneWhenNothingChanged() {
        let provider = FakePermissionProvider([.accessibility: .denied])
        let center = PermissionCenter(provider: provider, defaults: defaults)
        let changes = ChangeCount()
        withObservationTracking { _ = center.statuses } onChange: { changes.add() }

        center.refresh()
        #expect(changes.value == 0)

        provider.statuses[.accessibility] = .granted
        center.refresh()
        #expect(changes.value == 1)
    }

    @Test func allGrantedOnlyWhenEveryPermissionIs() {
        let provider = FakePermissionProvider([.microphone: .granted, .systemAudio: .granted, .accessibility: .denied])
        let center = PermissionCenter(provider: provider, defaults: defaults)
        #expect(!center.allGranted)

        provider.statuses[.accessibility] = .granted
        center.refresh()
        #expect(center.allGranted)
    }

    @Test func setupIsSkippedWhenEverythingIsAlreadyGranted() {
        let allGranted = Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0, PermissionStatus.granted) })
        let center = PermissionCenter(provider: FakePermissionProvider(allGranted), defaults: defaults)
        #expect(!center.needsSetupOnLaunch)
    }
}
