import EscribaCore
import SwiftUI

struct LibraryView: View {
    static let windowID = "library"

    @Environment(LibraryModel.self) private var library
    @State private var isTargeted = false

    var body: some View {
        @Bindable var library = library
        NavigationSplitView {
            List(library.transcripts, selection: $library.selection) { transcript in
                TranscriptRow(transcript: transcript)
                    .contextMenu {
                        Button("Delete", role: .destructive) { library.delete(transcript.id) }
                    }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240)
            .safeAreaInset(edge: .bottom) {
                switch library.activity {
                case .idle:
                    EmptyView()
                case .preparingSpeakerModels(let fileName, let progress):
                    ActivityStatus(text: "Getting speaker detection ready for \(fileName)…", progress: progress)
                case .transcribing(let fileName, let progress):
                    ActivityStatus(text: "Transcribing \(fileName)…", progress: progress)
                }
            }
        } detail: {
            if let id = library.selection, let transcript = library.transcripts.first(where: { $0.id == id }) {
                TranscriptView(transcript: transcript)
            } else {
                ContentUnavailableView(
                    library.transcripts.isEmpty ? "No Transcripts" : "No Transcript Selected",
                    systemImage: "waveform.badge.plus",
                    description: Text("Drop an audio or video file here, or choose Transcribe File…")
                )
            }
        }
        .toolbar {
            Button("Transcribe File…", systemImage: "plus") { library.chooseFile() }
                .keyboardShortcut("o")
                .disabled(library.activity != .idle)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: \.isFileURL) else { return false }
            library.transcribe(url)
            return true
        } isTargeted: { isTargeted = $0 }
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .alert("Something Went Wrong", isPresented: Binding(
            get: { library.failure != nil },
            set: { if !$0 { library.failure = nil } }
        )) {
            Button("OK") { library.failure = nil }
        } message: {
            Text(library.failure ?? "")
        }
        .frame(minWidth: 700, minHeight: 440)
    }
}

private struct TranscriptRow: View {
    let transcript: Transcript

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(transcript.title).lineLimit(1)
            Text("\(transcript.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(Duration.seconds(transcript.duration).formatted(.time(pattern: .minuteSecond)))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct ActivityStatus: View {
    let text: String
    let progress: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
            ProgressView(value: progress)
        }
        .padding(10)
        .background(.bar)
    }
}
