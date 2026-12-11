import SwiftUI

struct SettingsView: View {
    @Environment(ModelState.self) private var model
    @State private var choosingFolder = false

    var body: some View {
        Form {
            Section("Model") {
                ModelStatusView(phase: model.phase)
                if case .failed = model.phase {
                    Button("Try Again") { model.provision() }
                }
                LabeledContent("Custom model folder") {
                    HStack {
                        Text(model.customFolder?.path(percentEncoded: false) ?? "None")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Choose…") { choosingFolder = true }
                        if model.customFolder != nil {
                            Button("Clear") { model.setCustomFolder(nil) }
                        }
                    }
                }
                Text("A folder with a bundle exported by cohere-metal. When set, Escriba uses it instead of downloading the model.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            DictationSettingsSection()
            LanguageSettingsSection()
            LiveSessionSettingsSection()
            ObsidianSettingsSection()
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let folder) = result {
                model.setCustomFolder(folder)
            }
        }
    }
}

struct ModelStatusView: View {
    let phase: ModelState.Phase

    var body: some View {
        switch phase {
        case .checking:
            Label("Checking the model…", systemImage: "magnifyingglass")
        case .downloading(let percent):
            ProgressView(value: Double(percent), total: 100) {
                Text("Downloading the model… \(percent)%")
            }
        case .loading:
            Label("Loading the model…", systemImage: "hourglass")
        case .ready:
            Label("Model ready", systemImage: "checkmark.circle")
        case .notPublished:
            Label(
                "The Escriba model isn't published yet. Choose a custom model folder to use one you exported.",
                systemImage: "exclamationmark.triangle"
            )
        case .failed(let message):
            Label("The model couldn't be loaded. \(message)", systemImage: "xmark.octagon")
        }
    }
}
