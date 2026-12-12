import EscribaCore
import SwiftUI

/// Edits one **Speaker Label**. Return saves it; a blank label goes back to the generic name.
struct SpeakerLabelField: View {
    let speaker: Speaker
    let rename: (String) -> Void
    @State private var label: String

    init(speaker: Speaker, rename: @escaping (String) -> Void) {
        self.speaker = speaker
        self.rename = rename
        _label = State(initialValue: speaker.label ?? "")
    }

    var body: some View {
        TextField(Speaker(id: speaker.id, role: speaker.role).name, text: $label)
            .textFieldStyle(.roundedBorder)
            .onSubmit { rename(label) }
            .onChange(of: speaker.label) { _, new in label = new ?? "" }
    }
}

/// Every Speaker of a Transcript, to label and **Merge Speakers**.
struct SpeakersPanel: View {
    let transcript: Transcript
    let rename: (Speaker.ID, String) -> Void
    let merge: (Speaker.ID, Speaker.ID) -> Void
    let resolveSuggestion: (Speaker.ID, _ accept: Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Speakers").font(.headline)
            ForEach(transcript.speakers) { speaker in
                HStack(spacing: 8) {
                    Circle().fill(speaker.color).frame(width: 10, height: 10)
                    SpeakerLabelField(speaker: speaker) { rename(speaker.id, $0) }
                        .frame(width: 160)
                    if speaker.isLabelSuggested {
                        SuggestedLabelButtons(speaker: speaker) { resolveSuggestion(speaker.id, $0) }
                    }
                    Text(utteranceCount(speaker))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 90, alignment: .leading)
                    Menu("Merge Into") {
                        ForEach(mergeTargets(for: speaker)) { other in
                            Button(other.name) { merge(speaker.id, other.id) }
                        }
                    }
                    .fixedSize()
                    .disabled(mergeTargets(for: speaker).isEmpty)
                    .help(speaker.role == .me
                        ? "Me is the microphone, so it can't be merged with the Source App's Speakers"
                        : "Move all of \(speaker.name)'s Utterances to another Speaker, who keeps their label")
                }
            }
            Text("Press Return to save a label. Leave it empty for the generic name. A label makes the voice known, so later Transcripts suggest it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
    }

    /// Me never merges, in either direction (`CorrectionError.mergingMe`).
    private func mergeTargets(for speaker: Speaker) -> [Speaker] {
        guard speaker.role == .diarized else { return [] }
        return transcript.speakers.filter { $0.id != speaker.id && $0.role == .diarized }
    }

    private func utteranceCount(_ speaker: Speaker) -> String {
        let count = transcript.utterances.count { $0.speaker == speaker.id }
        return count == 1 ? "1 utterance" : "\(count) utterances"
    }
}

/// Accepts or rejects a Speaker Label suggested because the voice sounds like a Known Voice.
struct SuggestedLabelButtons: View {
    let speaker: Speaker
    let resolve: (_ accept: Bool) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text("Suggested")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Button("Accept", systemImage: "checkmark.circle") { resolve(true) }
                .help("Keep \u{201C}\(speaker.name)\u{201D}: this voice sounds like \(speaker.name) in other Transcripts")
            Button("Reject", systemImage: "xmark.circle") { resolve(false) }
                .help("This isn't \(speaker.name). Escriba won't suggest \(speaker.name) for this Speaker again")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .fixedSize()
    }
}

/// Rewrites an Utterance's text.
struct EditTextSheet: View {
    let utterance: Utterance
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String

    init(utterance: Utterance, save: @escaping (String) -> Void) {
        self.utterance = utterance
        self.save = save
        _text = State(initialValue: utterance.text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit Text").font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .frame(minWidth: 420, minHeight: 120)
                .border(.separator)
            if !utterance.words.isEmpty {
                Text("Word timings don't follow an edit, so playback will start from the beginning of this utterance.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    save(text)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty || trimmed == utterance.text)
            }
        }
        .padding(20)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension Speaker {
    var color: Color { Color(hue: hue, saturation: 0.7, brightness: 0.8) }
}
