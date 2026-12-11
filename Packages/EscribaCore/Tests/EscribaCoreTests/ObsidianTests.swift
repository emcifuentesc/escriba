import Foundation
import Testing
@testable import EscribaCore

@Suite struct ObsidianTests {
    static let utc = TimeZone(identifier: "UTC")!

    /// A Live Session: Me, a labeled Speaker, an unlabeled one, and a label Obsidian can't link.
    static let meeting = Transcript(
        id: UUID(uuidString: "A1B2C3D4-0000-0000-0000-000000000004")!,
        title: "Revisión: \"Q4\" con Ana",
        createdAt: Date(timeIntervalSince1970: 1_765_000_000),
        language: .spanish,
        stage: .finalized,
        speakers: [
            Speaker(id: 1, role: .me),
            Speaker(id: 2, label: "Ana Pérez"),
            Speaker(id: 3),
            Speaker(id: 4, label: "Bo #2"),
        ],
        utterances: [
            Utterance(speaker: 1, start: 0.4, end: 2, text: "Empecemos.", words: []),
            Utterance(speaker: 2, start: 2.5, end: 5, text: "Sí: la agenda es corta.", words: []),
            Utterance(speaker: 3, start: 5, end: 7, text: "Vale.", words: []),
            Utterance(speaker: 4, start: 3_600, end: 3_604.6, text: "Adiós.", words: []),
        ],
        libraryTracks: [LibraryTrack(role: .me, fileName: "Me.caf"), LibraryTrack(role: .diarized, fileName: "App.caf")]
    )

    @Test func noteWithWikilinksLinksOnlyLabeledSpeakersOtherThanMe() {
        #expect(ObsidianNote.render(Self.meeting, source: .liveSession(sourceApp: "Zoom"), wikilinks: true, timeZone: Self.utc) == #"""
        ---
        escriba-id: A1B2C3D4-0000-0000-0000-000000000004
        title: "Revisión: \"Q4\" con Ana"
        date: 2025-12-06T05:46:40
        duration: "01:00:04"
        source: "Live Session: Zoom"
        language: "es"
        speakers:
          - "Me"
          - "Ana Pérez"
          - "Speaker 3"
          - "Bo #2"
        tags:
          - meeting
          - escriba
        ---

        # Revisión: "Q4" con Ana

        **Me** [00:00:00]: Empecemos.

        **[[Ana Pérez]]** [00:00:02]: Sí: la agenda es corta.

        **Speaker 3** [00:00:05]: Vale.

        **Bo #2** [01:00:00]: Adiós.

        """#)
    }

    @Test func noteWithoutWikilinks() {
        #expect(ObsidianNote.render(Self.meeting, source: .file(name: "reunión.m4a"), wikilinks: false, timeZone: Self.utc) == #"""
        ---
        escriba-id: A1B2C3D4-0000-0000-0000-000000000004
        title: "Revisión: \"Q4\" con Ana"
        date: 2025-12-06T05:46:40
        duration: "01:00:04"
        source: "reunión.m4a"
        language: "es"
        speakers:
          - "Me"
          - "Ana Pérez"
          - "Speaker 3"
          - "Bo #2"
        tags:
          - meeting
          - escriba
        ---

        # Revisión: "Q4" con Ana

        **Me** [00:00:00]: Empecemos.

        **Ana Pérez** [00:00:02]: Sí: la agenda es corta.

        **Speaker 3** [00:00:05]: Vale.

        **Bo #2** [01:00:00]: Adiós.

        """#)
    }

    @Test func labeledMeIsNeverLinkedAndEmptyTranscriptsHaveNoSpeakers() {
        let labeledMe = Transcript(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000005")!, title: "Solo",
            createdAt: Date(timeIntervalSince1970: 0), language: .english, stage: .finalized,
            speakers: [Speaker(id: 1, label: "Emanuel", role: .me)],
            utterances: [Utterance(speaker: 1, start: 0, end: 1, text: "Hi.", words: [])]
        )
        #expect(ObsidianNote.render(labeledMe, source: .file(name: nil), wikilinks: true, timeZone: Self.utc)
            .hasSuffix("**Emanuel** [00:00:00]: Hi.\n"))
        let empty = Transcript(id: labeledMe.id, title: "Silence", createdAt: labeledMe.createdAt, language: .english)
        let note = ObsidianNote.render(empty, source: .file(name: nil), wikilinks: true, timeZone: Self.utc)
        #expect(note.contains("\nspeakers: []\n"))
        #expect(note.contains("\nsource: \"File Transcription\"\n"))
        #expect(note.hasSuffix("---\n\n# Silence\n"))
    }

    @Test func yamlEscaping() {
        #expect(ObsidianNote.yaml("Interview: Ana & Bo") == #""Interview: Ana & Bo""#)
        #expect(ObsidianNote.yaml(#"Say "hi" \ bye"#) == #""Say \"hi\" \\ bye""#)
        #expect(ObsidianNote.yaml("Año nuevo, señoría, ¿qué?") == #""Año nuevo, señoría, ¿qué?""#)
        #expect(ObsidianNote.yaml("two\nlines\tand\u{7}bell") == #""two\nlines\tand\u0007bell""#)
        #expect(ObsidianNote.yaml("no") == #""no""#)
    }

    @Test func fileNameIsSanitizedAndStable() {
        #expect(ObsidianNote.fileName(for: Self.meeting, timeZone: Self.utc) == "2025-12-06 Revisión Q4 con Ana (a1b2c3d4).md")
        func name(_ title: String) -> String {
            var transcript = Self.meeting
            transcript.title = title
            return ObsidianNote.fileName(for: transcript, timeZone: Self.utc)
        }
        #expect(name("Interview: Ana & Bo") == "2025-12-06 Interview Ana & Bo (a1b2c3d4).md")
        #expect(name(#"a/b\c*d?e"f<g>h|i[[j]]#k^l"#) == "2025-12-06 a b c d e f g h i j k l (a1b2c3d4).md")
        #expect(name("  ..hidden.  ") == "2025-12-06 hidden (a1b2c3d4).md")
        #expect(name("/:") == "2025-12-06 Transcript (a1b2c3d4).md")
        #expect(name("Zoom, 6 dic 2025, 5:46") == "2025-12-06 Zoom, 6 dic 2025, 5 46 (a1b2c3d4).md")
        let long = name(String(repeating: "会議", count: 100))
        #expect(long.utf8.count <= 255)
        #expect(long == "2025-12-06 " + String(repeating: "会議", count: 20) + " (a1b2c3d4).md")
        #expect(name("Interview: Ana & Bo") == name("Interview: Ana & Bo"))
    }

    @Test func idIsReadFromFrontmatterOnly() {
        let id = Self.meeting.id
        #expect(ObsidianNote.id(inNote: ObsidianNote.render(Self.meeting, source: .file(name: nil), wikilinks: true)) == id)
        #expect(ObsidianNote.id(inNote: "---\ntitle: x\nescriba-id: \"\(id.uuidString.lowercased())\"\n---\nbody") == id)
        #expect(ObsidianNote.id(inNote: "---\ntitle: x\n---\nescriba-id: \(id.uuidString)") == nil)
        #expect(ObsidianNote.id(inNote: "escriba-id: \(id.uuidString)") == nil)
        #expect(ObsidianNote.id(inNote: "---\r\nescriba-id: \(id.uuidString)\r\n---\r\n") == id)
        #expect(ObsidianNote.id(inNote: "") == nil)
    }

    @Test func resendingFindsTheNoteByIDAfterARename() throws {
        let vault = try Self.scratchVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let target = VaultTarget(vault: vault, subfolder: "/Meetings/Escriba/ ")
        #expect(target.subfolder == "Meetings/Escriba")
        #expect(target.isObsidianVault)

        let first = target.destination(for: Self.meeting, timeZone: Self.utc)
        #expect(first == .new(target.folder.appending(path: "2025-12-06 Revisión Q4 con Ana (a1b2c3d4).md")))
        try target.write(ObsidianNote.render(Self.meeting, source: .file(name: nil), wikilinks: true), to: first)
        let unrelated = target.folder.appending(path: "Other.md")
        try "---\nescriba-id: \(UUID().uuidString)\n---\n".write(to: unrelated, atomically: true, encoding: .utf8)

        var renamed = Self.meeting
        renamed.title = "Weekly sync"
        #expect(target.destination(for: renamed, timeZone: Self.utc) == .existing(first.url))

        let sibling = Transcript(id: UUID(), title: "Revisión", createdAt: Self.meeting.createdAt, language: .spanish)
        #expect(target.destination(for: sibling, timeZone: Self.utc) == .new(target.folder.appending(path: ObsidianNote.fileName(for: sibling, timeZone: Self.utc))))
    }

    @Test func aNoteWithTheSameFileNameButNoIDStillCountsAsExisting() throws {
        let vault = try Self.scratchVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let target = VaultTarget(vault: vault, subfolder: "")
        let url = vault.appending(path: ObsidianNote.fileName(for: Self.meeting, timeZone: Self.utc))
        try "my own note".write(to: url, atomically: true, encoding: .utf8)
        #expect(target.destination(for: Self.meeting, timeZone: Self.utc) == .existing(url))
    }

    @Test func aFolderWithoutDotObsidianIsNotAVault() throws {
        let folder = URL.temporaryDirectory.appending(path: "escriba-not-a-vault-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(!VaultTarget(vault: folder, subfolder: "").isObsidianVault)
        try "".write(to: folder.appending(path: ".obsidian"), atomically: true, encoding: .utf8)
        #expect(!VaultTarget(vault: folder, subfolder: "").isObsidianVault)
    }

    @Test func openURLEncodesVaultAndPath() {
        let target = VaultTarget(vault: URL(filePath: "/Users/x/Mi Bóveda & Co", directoryHint: .isDirectory), subfolder: "Reuniones")
        let note = target.folder.appending(path: "2025-12-06 Revisión Q4 con Ana (a1b2c3d4).md")
        #expect(target.openURL(for: note).absoluteString
            == "obsidian://open?vault=Mi%20B%C3%B3veda%20%26%20Co&file=Reuniones%2F2025-12-06%20Revisi%C3%B3n%20Q4%20con%20Ana%20%28a1b2c3d4%29.md")
    }

    @Test func settingsDefaultToWikilinksAndOpeningTheNote() throws {
        let defaults = try #require(UserDefaults(suiteName: "escriba-obsidian-\(UUID().uuidString)"))
        let settings = ObsidianSettings(defaults: defaults)
        #expect(settings.vaultTarget == nil)
        #expect(settings.wikilinks)
        #expect(settings.opensNote)
        defaults.set("/tmp/vault", forKey: ObsidianSettings.vaultKey)
        defaults.set("Notes/", forKey: ObsidianSettings.subfolderKey)
        defaults.set(false, forKey: ObsidianSettings.wikilinksKey)
        #expect(settings.vaultTarget == VaultTarget(vault: URL(filePath: "/tmp/vault", directoryHint: .isDirectory), subfolder: "Notes"))
        #expect(!settings.wikilinks)
    }

    @Test func sourceOfALiveSessionAndOfAMissingFile() {
        #expect(ObsidianNote.Source(of: Self.meeting) == .liveSession(sourceApp: nil))
        #expect(ObsidianNote.Source.liveSession(sourceApp: nil).text == "Live Session")
        let file = Transcript(title: "x", language: .english, originalFileBookmark: Data("gone".utf8))
        #expect(ObsidianNote.Source(of: file) == .file(name: nil))
    }

    static func scratchVault() throws -> URL {
        let vault = URL.temporaryDirectory.appending(path: "escriba-vault-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: vault.appending(path: ".obsidian"), withIntermediateDirectories: true)
        return vault
    }
}
