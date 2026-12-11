import AppKit
import EscribaCore
import SwiftUI

/// The Vault Target "Send to Obsidian" writes into, and how the note is written.
struct ObsidianSettingsSection: View {
    @AppStorage(ObsidianSettings.vaultKey) private var vaultPath = ""
    @AppStorage(ObsidianSettings.subfolderKey) private var subfolder = ""
    @AppStorage(ObsidianSettings.wikilinksKey) private var wikilinks = true
    @AppStorage(ObsidianSettings.opensNoteKey) private var opensNote = true

    var body: some View {
        Section("Obsidian") {
            LabeledContent("Vault") {
                HStack {
                    Text(vaultPath.isEmpty ? "None" : vaultPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Button("Choose…", action: chooseVault)
                    if !vaultPath.isEmpty {
                        Button("Clear") { vaultPath = "" }
                    }
                }
            }
            if !vaultPath.isEmpty, !VaultTarget(vault: URL(filePath: vaultPath, directoryHint: .isDirectory), subfolder: "").isObsidianVault {
                Label("This folder isn't an Obsidian vault because it has no .obsidian folder. Notes are still written there and shown in Finder instead of Obsidian.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            TextField("Folder in the vault", text: $subfolder, prompt: Text("Top level"))
            Toggle("Link Speaker Labels as [[wikilinks]]", isOn: $wikilinks)
            Toggle("Open the note after sending", isOn: $opensNote)
            Text("Send to Obsidian is in each Transcript's Export menu. Sending again replaces the same note, after asking. Generic Speakers and Me are never linked.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func chooseVault() {
        let panel = NSOpenPanel()
        panel.message = "Choose your Obsidian vault folder."
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        vaultPath = url.path(percentEncoded: false)
    }
}
