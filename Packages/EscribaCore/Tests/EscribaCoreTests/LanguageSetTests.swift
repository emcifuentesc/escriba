import Foundation
import Testing
@testable import EscribaCore

struct LanguageSetTests {
    @Test func membersFollowTheModelsOrderWithoutDuplicates() {
        #expect(LanguageSet(.spanish, .auto, .english, .spanish).members == [.auto, .english, .spanish])
    }

    @Test func emptySetCannotBeMade() {
        #expect(LanguageSet([Language]()) == nil)
        #expect(LanguageSet(.english).removing(.english) == nil)
    }

    @Test func insertingAndRemoving() {
        let set = LanguageSet(.english).inserting(.spanish)

        #expect(set.members == [.english, .spanish])
        #expect(set.removing(.english)?.members == [.spanish])
        #expect(set.removing(.french) == set)
    }

    @Test func nextCyclesThroughTheSetIncludingAuto() {
        let set = LanguageSet(.auto, .english, .spanish)
        var active = ActiveLanguage(.english, in: set)

        active = active.next()
        #expect(active.language == .spanish)
        active = active.next()
        #expect(active.language == .auto)
        active = active.next()
        #expect(active.language == .english)
    }

    @Test func nextInASingleLanguageSetStaysPut() {
        #expect(ActiveLanguage(.spanish, in: LanguageSet(.spanish)).next().language == .spanish)
    }

    @Test func activeLanguageOutsideTheSetFallsBackToItsFirstMember() {
        #expect(ActiveLanguage(.french, in: LanguageSet(.english, .spanish)).language == .english)
    }

    @Test func changingTheSetKeepsTheActiveLanguageWhenItStillCan() {
        let active = ActiveLanguage(.spanish, in: LanguageSet(.english, .spanish))

        #expect(active.with(LanguageSet(.spanish, .french)).language == .spanish)
        #expect(active.with(LanguageSet(.french, .german)).language == .german)
    }
}

struct LanguageSettingsTests {
    private func settings(_ name: String) throws -> (LanguageSettings, UserDefaults) {
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return (LanguageSettings(defaults: defaults), defaults)
    }

    @MainActor @Test func defaultsToEnglishOnly() throws {
        let (settings, _) = try settings("LanguageSettingsTests.default")

        #expect(settings.active == ActiveLanguage(.english, in: LanguageSet(.english)))
        #expect(settings.shortcut.title == "⌃⌥L")
    }

    @Test func remembersTheSetTheActiveLanguageAndTheShortcut() throws {
        let (settings, defaults) = try settings("LanguageSettingsTests.remember")
        let controlShiftSpace = try KeyCombination(keyCode: 49, modifiers: [.control, .shift])

        settings.active = ActiveLanguage(.auto, in: LanguageSet(.auto, .english, .spanish))
        settings.shortcut = controlShiftSpace

        let reloaded = LanguageSettings(defaults: defaults)
        #expect(reloaded.active == ActiveLanguage(.auto, in: LanguageSet(.auto, .english, .spanish)))
        #expect(reloaded.shortcut == controlShiftSpace)
    }

    @MainActor @Test func migratesTheShortcutChosenBeforeRecording() throws {
        let (settings, defaults) = try settings("LanguageSettingsTests.migrate")
        defaults.set("controlOptionCommandL", forKey: LanguageSettings.legacyHotkeyKey)

        #expect(settings.shortcut.title == "⌃⌥⌘L")
    }

    @Test func damagedPreferencesFallBackToANonEmptySet() throws {
        let (settings, defaults) = try settings("LanguageSettingsTests.damaged")
        defaults.set(["klingon"], forKey: LanguageSettings.setKey)
        defaults.set("es", forKey: LanguageSettings.activeKey)

        #expect(settings.active == .default)
    }
}
