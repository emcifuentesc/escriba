import EscribaCore
import SwiftUI

/// The people Escriba recognizes by voice, each one forgettable. Forgetting keeps the Speaker Labels already given and
/// only stops the suggestions.
struct KnownVoicesSettingsSection: View {
    @Environment(LibraryModel.self) private var library
    @State private var forgettingAll = false

    var body: some View {
        let voices = library.knownVoices
        Section {
            if voices.isEmpty {
                Text("None yet. Label a Speaker in a Transcript, and Escriba suggests that label when it hears the voice again.")
                    .foregroundStyle(.secondary)
            }
            ForEach(voices) { voice in
                LabeledContent(voice.label) {
                    HStack {
                        Text(voice.transcriptCount == 1 ? "1 Transcript" : "\(voice.transcriptCount) Transcripts")
                            .foregroundStyle(.secondary)
                        Button("Forget") { library.forgetVoices([voice.label]) }
                            .help("Stop suggesting \(voice.label). Transcripts keep the label")
                    }
                }
            }
        } header: {
            Text("Known Voices")
        } footer: {
            HStack {
                Text("Speaker Labels you give become Known Voices, suggested when Escriba hears the same voice in a new Transcript.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Forget All…") { forgettingAll = true }
                    .disabled(voices.isEmpty)
            }
        }
        .confirmationDialog("Forget all Known Voices?", isPresented: $forgettingAll) {
            Button("Forget All", role: .destructive) { library.forgetVoices(Set(voices.map(\.label))) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Escriba stops suggesting Speaker Labels until you label Speakers again. Transcripts keep their labels.")
        }
    }
}
