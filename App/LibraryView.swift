import EscribaCore
import SwiftUI

struct LibraryView: View {
    static let windowID = "library"

    @Environment(LibraryModel.self) private var library
    @Environment(LiveSessionFeature.self) private var liveSession
    @Environment(\.appearsActive) private var appearsActive
    @State private var isTargeted = false
    @State private var renaming: Transcript?
    @State private var newTitle = ""
    @State private var deleting: [Transcript] = []

    var body: some View {
        @Bindable var library = library
        let visible = library.visibleTranscripts
        NavigationSplitView {
            List(visible, selection: $library.selectedIDs) { transcript in
                TranscriptRow(transcript: transcript)
            }
            .contextMenu(forSelectionType: Transcript.ID.self) { ids in
                let chosen = deletable(ids)
                Button("Rename…") { chosen.first.map(startRenaming) }
                    .disabled(ids.count != 1 || chosen.count != 1)
                Button(chosen.count > 1 ? "Delete \(chosen.count) Transcripts…" : "Delete…", role: .destructive) {
                    deleting = chosen
                }
                .disabled(chosen.isEmpty)
            }
            .searchable(text: $library.searchText, placement: .sidebar, prompt: "Search titles and text")
            .overlay {
                if visible.isEmpty && !library.transcripts.isEmpty {
                    ContentUnavailableView.search(text: library.searchText)
                }
            }
            .onDeleteCommand { deleting = deletable(library.selectedIDs) }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240)
            .safeAreaInset(edge: .bottom) {
                if !library.queue.items.isEmpty {
                    QueueSection(queue: library.queue)
                }
            }
        } detail: {
            if let id = library.selection, let transcript = library.transcripts.first(where: { $0.id == id }) {
                // A fresh view per Transcript. Reusing one carried the previous Transcript's scroll position into the
                // new one's lazy rows, and layout never settled until AppKit crashed.
                TranscriptView(transcript: transcript)
                    .id(transcript.id)
            } else if library.selectedIDs.count > 1 {
                let chosen = deletable(library.selectedIDs)
                ContentUnavailableView {
                    Label("\(library.selectedIDs.count) Transcripts Selected", systemImage: "doc.on.doc")
                } actions: {
                    Button("Delete \(chosen.count) Transcripts…", role: .destructive) { deleting = chosen }
                        .disabled(chosen.isEmpty)
                }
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
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            library.transcribe(files)
            return !files.isEmpty
        } isTargeted: { isTargeted = $0 }
        .onChange(of: appearsActive, initial: true) { library.isWindowActive = appearsActive }
        .onDisappear { library.isWindowActive = false }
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
        .alert("Rename Transcript", isPresented: isPresent($renaming), presenting: renaming) { transcript in
            TextField("Title", text: $newTitle)
            Button("Rename") { library.rename(transcript.id, to: newTitle) }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            deleting.count == 1 ? "Delete “\(deleting[0].title)”?" : "Delete \(deleting.count) Transcripts?",
            isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } })
        ) {
            Button("Delete", role: .destructive) { library.delete(Set(deleting.map(\.id))) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteMessage)
        }
        .frame(minWidth: 700, minHeight: 440)
    }

    private func startRenaming(_ transcript: Transcript) {
        newTitle = transcript.title
        renaming = transcript
    }

    /// The chosen Transcripts that can be deleted, in Library order. The running Live Session keeps saving its draft
    /// under its own title until Finalize, so it can't be renamed or deleted.
    private func deletable(_ ids: Set<Transcript.ID>) -> [Transcript] {
        library.visibleTranscripts.filter { ids.contains($0.id) && $0.id != liveSession.transcriptID }
    }

    private var deleteMessage: String {
        let recorded = deleting.contains { !$0.libraryTracks.isEmpty }
        if deleting.count == 1 {
            return recorded
                ? "The Transcript and its recorded audio are removed from the Library."
                : "The Transcript is removed from the Library. The original file stays where it is."
        }
        return recorded
            ? "The Transcripts and any audio Escriba recorded for them are removed from the Library. Original files stay where they are."
            : "The Transcripts are removed from the Library. The original files stay where they are."
    }

    private func isPresent(_ item: Binding<Transcript?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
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

private struct QueueSection: View {
    let queue: Queue

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Queue").font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                if queue.items.contains(where: \.state.isCompleted) {
                    Button("Clear") { queue.clearCompleted() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(queue.items) { item in
                        QueueRow(item: item, activity: queue.activity) { queue.cancel(item.id) }
                    }
                }
            }
            .frame(maxHeight: 180)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(.bar)
    }
}

private struct QueueRow: View {
    let item: QueueItem
    let activity: InteractiveActivity
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(item.name)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if item.isCancellable {
                    Button("Cancel", systemImage: "xmark.circle.fill", action: cancel)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Cancel")
                }
            }
            switch item.state {
            case .queued:
                status("Waiting")
            case .running(let phase, let progress) where phase == .decoding || progress == 0:
                ProgressView().progressViewStyle(.linear)
                status(phase.title)
            case .running(let phase, let progress):
                ProgressView(value: progress)
                status("\(phase.title) · \(progress.formatted(.percent.precision(.fractionLength(0))))")
            case .paused(_, let progress):
                ProgressView(value: progress)
                status(activity.claims.contains(.liveSession) ? "Paused for Live Session" : "Paused for Dictation")
            case .finished:
                Label("Done", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(3)
            case .cancelled:
                status("Cancelling…")
            }
        }
    }

    private func status(_ text: String) -> some View {
        Text(text).font(.caption2).foregroundStyle(.secondary)
    }
}

private extension QueueItem {
    var isCancellable: Bool {
        switch state {
        case .queued, .running, .paused: true
        case .finished, .failed, .cancelled: false
        }
    }
}

private extension TranscriptionPhase {
    var title: String {
        switch self {
        case .preparing: "Getting ready"
        case .decoding: "Decoding"
        case .finalizing: "Transcribing and identifying speakers"
        }
    }
}
