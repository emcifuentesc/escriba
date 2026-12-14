import EscribaCore
import SwiftUI

/// Settings for the **Dictation** vocabulary: **Replacements** and **Spoken Commands**.
struct DictationVocabularySection: View {
    @Environment(DictationFeature.self) private var dictation
    @Environment(LanguageFeature.self) private var language

    var body: some View {
        @Bindable var dictation = dictation
        Section("Vocabulary") {
            ForEach($dictation.vocabulary.replacements) { $replacement in
                HStack {
                    TextField("Spoken", text: $replacement.spoken, prompt: Text("When I say"))
                        .labelsHidden()
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                    TextField("Written", text: $replacement.written, prompt: Text("Write"))
                        .labelsHidden()
                    Button("Remove", systemImage: "minus.circle") {
                        let id = replacement.id
                        dictation.vocabulary.replacements.removeAll { $0.id == id }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
            }
            Button("Add Replacement", systemImage: "plus") {
                dictation.vocabulary.replacements.append(Replacement(spoken: "", written: ""))
            }
            Text("Each Replacement writes a word or phrase the way you want it, like \u{201C}escriba\u{201D} as \u{201C}Escriba\u{201D}. It matches whole words, in any case.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Spoken commands", isOn: $dictation.vocabulary.commandsEnabled)
            Text(commandsCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var commandsCaption: String {
        let languages = language.active.set.members.contains(.auto)
            ? Language.allCases
            : language.active.set.members
        let lists = languages.compactMap { language in
            SpokenCommand.words[language].map { words in
                "\(language.name): \(words.map { "\u{201C}\($0.phrase)\u{201D}" }.formatted(.list(type: .and)))."
            }
        }
        guard !lists.isEmpty else {
            return "None of your languages has spoken commands yet."
        }
        return "When on, these words write punctuation and line breaks instead of themselves.\n" + lists.joined(separator: "\n")
    }
}
