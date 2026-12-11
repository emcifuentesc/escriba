import EscribaCore
import SwiftUI

struct TranscriptView: View {
    let transcript: Transcript
    @Environment(LibraryModel.self) private var library

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                header
                Divider()
                if transcript.utterances.isEmpty {
                    Text("No speech was found in this recording.")
                        .foregroundStyle(.secondary)
                }
                ForEach(transcript.utterances.indices, id: \.self) { index in
                    UtteranceRow(utterance: transcript.utterances[index], speaker: transcript.speaker(transcript.utterances[index].speaker))
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(transcript.title)
        .toolbar {
            Menu("Export", systemImage: "square.and.arrow.up") {
                ForEach(ExportFormat.allCases, id: \.self) { format in
                    Button("\(format.displayName)…") { library.export(transcript, as: format) }
                }
            }
            .help("Export this Transcript to a file")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(transcript.title).font(.title2.bold())
            Text([
                transcript.createdAt.formatted(date: .abbreviated, time: .shortened),
                transcript.language.displayName,
                Duration.seconds(transcript.duration).formatted(.time(pattern: .minuteSecond)),
            ].joined(separator: " · "))
            .foregroundStyle(.secondary)
            if let bookmark = transcript.originalFileBookmark {
                if let url = OriginalFile.resolve(bookmark) {
                    Button(url.lastPathComponent, systemImage: "doc") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .buttonStyle(.link)
                    .help("Show the Original File in Finder")
                } else {
                    Label("The Original File was moved to the Trash or deleted", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct UtteranceRow: View {
    let utterance: Utterance
    let speaker: Speaker?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(Duration.seconds(utterance.start).formatted(.time(pattern: .minuteSecond)))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                if let speaker {
                    Text(speaker.name).font(.caption.bold()).foregroundStyle(.secondary)
                }
                Text(utterance.text).textSelection(.enabled)
            }
        }
    }
}

private extension Language {
    var displayName: String {
        self == .auto ? "Auto" : Locale.current.localizedString(forLanguageCode: rawValue) ?? rawValue
    }
}
