import Foundation
import Testing
@testable import EscribaCore

@Suite struct SourceAppCatalogTests {
    static let escriba = AudioProcess.Owner(pid: 1, name: "Escriba", bundleID: "com.emcifuentesc.Escriba", isApp: true)
    static let chrome = AudioProcess.Owner(pid: 10, name: "Google Chrome", bundleID: "com.google.Chrome", isApp: true)
    static let zoom = AudioProcess.Owner(pid: 20, name: "zoom.us", bundleID: "us.zoom.xos", isApp: true)
    static let music = AudioProcess.Owner(pid: 30, name: "Music", bundleID: "com.apple.Music", isApp: true)
    static let afplay = AudioProcess.Owner(pid: 40, name: "afplay", bundleID: nil, isApp: false)
    static let daemon = AudioProcess.Owner(pid: 50, name: "corespeechd", bundleID: "com.apple.CoreSpeech", isApp: false)

    static func apps(_ processes: [AudioProcess]) -> [SourceApp] {
        SourceAppCatalog.sourceApps(from: processes, excluding: escriba.pid)
    }

    @Test func appsPlayingSoundComeFirstThenByName() {
        let apps = Self.apps([
            AudioProcess(objectID: 100, isPlaying: false, owner: Self.zoom),
            AudioProcess(objectID: 101, isPlaying: false, owner: Self.chrome),
            AudioProcess(objectID: 102, isPlaying: true, owner: Self.music),
            AudioProcess(objectID: 103, isPlaying: true, owner: Self.afplay),
        ])

        #expect(apps.map(\.name) == ["afplay", "Music", "Google Chrome", "zoom.us"])
        #expect(apps.map(\.isPlaying) == [true, true, false, false])
    }

    @Test func helpersAreCapturedWithTheirAppAndAnyOfThemPlayingMakesItPlay() {
        let apps = Self.apps([
            AudioProcess(objectID: 110, isPlaying: false, owner: Self.chrome),
            AudioProcess(objectID: 112, isPlaying: true, owner: Self.chrome),
            AudioProcess(objectID: 111, isPlaying: false, owner: Self.chrome),
        ])

        #expect(apps == [SourceApp(id: 10, name: "Google Chrome", bundleID: "com.google.Chrome", processObjects: [110, 111, 112], isPlaying: true)])
    }

    @Test func processesThatArentAppsAreListedOnlyWhilePlaying() {
        let silent = Self.apps([
            AudioProcess(objectID: 120, isPlaying: false, owner: Self.afplay),
            AudioProcess(objectID: 121, isPlaying: false, owner: Self.daemon),
        ])
        let playing = Self.apps([AudioProcess(objectID: 120, isPlaying: true, owner: Self.afplay)])

        #expect(silent.isEmpty)
        #expect(playing.map(\.name) == ["afplay"])
    }

    @Test func escribaIsNeverASourceApp() {
        let apps = Self.apps([AudioProcess(objectID: 130, isPlaying: true, owner: Self.escriba)])

        #expect(apps.isEmpty)
    }

    @Test func appsWithTheSameNameStayApartInAStableOrder() {
        let other = AudioProcess.Owner(pid: 5, name: "zoom.us", bundleID: "us.zoom.xos", isApp: true)

        let apps = Self.apps([
            AudioProcess(objectID: 140, isPlaying: false, owner: Self.zoom),
            AudioProcess(objectID: 141, isPlaying: false, owner: other),
        ])

        #expect(apps.map(\.id) == [5, 20])
    }
}
