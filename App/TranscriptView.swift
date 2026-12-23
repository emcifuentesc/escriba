import AppKit
import EscribaCore
import SwiftUI

struct TranscriptView: View {
    let transcript: Transcript
    @Environment(LibraryModel.self) private var library
    @Environment(LiveSessionFeature.self) private var liveSession
    /// Nil until resolved, so the badge doesn't flash before the Original File is found.
    @State private var audio: AudioSource?
    @State private var player: TranscriptPlayer?
    @State private var showsSpeakers = false
    @State private var editing: EditedUtterance?
    @State private var discarding = false
    /// Whether the newest Utterance is in view, so a live Draft follows new Utterances only while the user hasn't
    /// scrolled back to read. A plain reference, not view state: scroll geometry changes while the lazy rows settle,
    /// and redrawing on each change fed back into layout until AppKit gave up and crashed.
    @State private var follow = Follow()

    private final class Follow {
        var isAtBottom = true
    }

    /// Scrolls a live Draft to each new Utterance while the user is at the bottom. Only attached while recording, so
    /// finished Transcripts don't track scroll geometry at all.
    private struct FollowsNewUtterances: ViewModifier {
        let isActive: Bool
        let count: Int
        let follow: Follow
        let proxy: ScrollViewProxy
        let bottomID: String

        func body(content: Content) -> some View {
            if isActive {
                content
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 40
                    } action: { [follow] _, atBottom in
                        follow.isAtBottom = atBottom
                    }
                    .onChange(of: count) {
                        guard follow.isAtBottom else { return }
                        withAnimation { proxy.scrollTo(bottomID, anchor: .bottom) }
                    }
            } else {
                content
            }
        }
    }
    @Environment(\.undoManager) private var undoManager

    private struct EditedUtterance: Identifiable {
        let id: Int
    }

    /// Corrections need settled Speakers. They stay open during a re-Finalize, which carries over whatever the
    /// Transcript has when it finishes.
    private var canCorrect: Bool { transcript.stage == .finalized }

    /// The Live Session's state while this is the Transcript it records into; nil otherwise.
    private var live: LiveSessionState? {
        liveSession.transcriptID == transcript.id ? liveSession.state : nil
    }

    /// A Draft left behind by a Live Session that never Finalized, offered Recover or Discard.
    private var isInterrupted: Bool {
        live == nil && transcript.stage == .draft && !transcript.libraryTracks.isEmpty
    }

    /// An interrupted Draft with no Utterances has no duration of its own, so it takes the recorded length.
    private var duration: TimeInterval {
        isInterrupted && transcript.utterances.isEmpty ? player?.duration ?? 0 : transcript.duration
    }

    private static let bottomID = "bottom"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Eager rows: a lazy stack's estimated heights kept moving the scroll geometry, and on macOS that
                // looped layout until AppKit crashed. A few hundred rows of text lay out quickly.
                VStack(alignment: .leading, spacing: 14) {
                    header
                    Divider()
                    SummarySection(transcript: transcript)
                    if transcript.utterances.isEmpty {
                        Text(live != nil ? "Listening. Utterances appear here as people pause."
                            : isInterrupted ? "Recover to transcribe what was recorded."
                            : transcript.stage == .draft ? "No Utterances were drafted. Finalizing transcribes the whole recording."
                            : "No speech was found in this recording.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(transcript.utterances.indices, id: \.self, content: row)
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .modifier(FollowsNewUtterances(
                isActive: live != nil, count: transcript.utterances.count, follow: follow, proxy: proxy, bottomID: Self.bottomID
            ))
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let time = SeekLink.time(url) else { return .systemAction }
            player?.play(from: time)
            return .handled
        })
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let player { PlaybackBar(player: player) }
        }
        .navigationTitle(transcript.title)
        .toolbar { toolbar }
        // The tracks are still being written while the session records, so playback waits for Finalize's mix.
        .task(id: [transcript.id.uuidString, String(live == nil)]) {
            player?.pause()
            player = nil
            audio = nil
            if live == nil { resolveAudio() }
        }
        // The Original File may have been moved, deleted or put back while Escriba was in the background.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if live == nil { resolveAudio() }
        }
        .onDisappear { player?.pause() }
        .onChange(of: transcript.utterances) { _, utterances in player?.follow(utterances) }
        .sheet(item: $editing) { editing in
            if transcript.utterances.indices.contains(editing.id) {
                EditTextSheet(utterance: transcript.utterances[editing.id]) { text in
                    correct("Edit Text") { try $0.editText(utterance: editing.id, text: text) }
                }
            }
        }
        .alert("Re-Finalize would lose corrections", isPresented: showsLostCorrections, presenting: library.pendingRefinalization) { _ in
            Button("Cancel", role: .cancel) { library.resolvePendingRefinalization(accept: false) }
            Button("Re-Finalize Anyway", role: .destructive) { library.resolvePendingRefinalization(accept: true) }
        } message: { pending in
            Text(Self.lostCorrectionsMessage(pending.result.lost))
        }
    }

    private func row(_ index: Int) -> some View {
        let utterance = transcript.utterances[index]
        return UtteranceRow(
            utterance: utterance,
            speaker: transcript.speaker(utterance.speaker),
            isDraft: transcript.stage == .draft,
            isPlayable: player != nil,
            currentWord: player?.currentWord.flatMap { $0.utterance == index ? $0.word : nil },
            isEdited: transcript.hasEditedText(utterance: index),
            canCorrect: canCorrect,
            rename: rename,
            resolveSuggestion: resolveSuggestion
        )
        .contextMenu {
            if canCorrect { utteranceMenu(index) }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button("Speakers", systemImage: "person.2") { showsSpeakers.toggle() }
                .help("Label and merge this Transcript's Speakers")
                .disabled(!canCorrect || transcript.speakers.isEmpty)
                .popover(isPresented: $showsSpeakers, arrowEdge: .bottom) {
                    SpeakersPanel(transcript: transcript, rename: rename, merge: merge, resolveSuggestion: resolveSuggestion)
                }
            Menu(transcript.stage == .draft ? "Finalize" : "Re-Finalize", systemImage: "arrow.trianglehead.2.clockwise") {
                Button("In \(transcript.language.name)") { refinalize(in: transcript.language) }
                Menu("In Another Language") {
                    ForEach(Language.allCases.filter { $0 != transcript.language }, id: \.self) { language in
                        Button(language.name) { refinalize(in: language) }
                    }
                }
                Picker("Number of Speakers", selection: speakerCount) { SpeakerCountOptions(besidesMe: hasMe) }
                    .pickerStyle(.menu)
            }
            .disabled(!canRefinalize)
            .help(live != nil
                ? "The Live Session Finalizes this Transcript when it stops"
                : canRefinalize
                ? "Queue a new pass to find the Speakers and words again, keeping your corrections"
                : "The audio is missing, so this Transcript can't be Finalized again")
            Button(transcript.summary == nil ? "Summarize" : "Summarize Again", systemImage: "text.append") {
                library.summarize(transcript)
            }
            .disabled(!canCorrect || transcript.utterances.isEmpty || library.summaries.isRunning(transcript.id))
            .help(library.summaries.unavailability(for: transcript)?.explanation
                ?? "Write an overview, key points and action items with Apple's on-device model. Nothing leaves your Mac.")
            Menu("Export", systemImage: "square.and.arrow.up") {
                ForEach(ExportFormat.allCases, id: \.self) { format in
                    Button("\(format.displayName)…") { library.export(transcript, as: format) }
                }
                Divider()
                Button("Send to Obsidian") { library.sendToObsidian(transcript) }
            }
            .help("Export this Transcript to a file, or send it to your Obsidian vault")
        }
    }

    /// An interrupted Live Session: Finalize what it recorded, or delete it.
    private var recoveryButtons: some View {
        HStack {
            Button("Recover") { liveSession.recover(transcript) }
                .disabled(liveSession.state != .idle)
                .help(liveSession.state == .idle
                    ? "Finalize what was recorded into a Transcript"
                    : "Recover once the running Live Session has finished")
            Button("Discard…", role: .destructive) { discarding = true }
                .help("Delete the recorded audio and this Draft Transcript")
        }
        .controlSize(.small)
        .confirmationDialog("Discard “\(transcript.title)”?", isPresented: $discarding) {
            Button("Discard", role: .destructive) { library.delete(transcript.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its recorded audio and Draft Transcript are deleted. This can't be undone.")
        }
    }

    private var showsLostCorrections: Binding<Bool> {
        Binding(
            get: { library.pendingRefinalization?.prior.id == transcript.id },
            set: { if !$0 { library.resolvePendingRefinalization(accept: false) } }
        )
    }

    private static func lostCorrectionsMessage(_ lost: [LostCorrection]) -> String {
        let list = lost.map { "• \($0)" }.joined(separator: "\n")
        return "These corrections couldn't be matched to the new Speakers and Utterances:\n\n\(list)\n\nCancel keeps the Transcript as it is."
    }

    private func rename(_ speaker: Speaker.ID, _ label: String) {
        correct("Rename Speaker") { try $0.rename(speaker: speaker, label: label) }
    }

    private func resolveSuggestion(_ speaker: Speaker.ID, accept: Bool) {
        if accept {
            correct("Accept Suggested Label") { try $0.acceptSuggestedLabel(speaker: speaker) }
        } else {
            correct("Reject Suggested Label") { try $0.rejectSuggestedLabel(speaker: speaker) }
        }
    }

    private func merge(_ merged: Speaker.ID, into survivor: Speaker.ID) {
        correct("Merge Speakers") { try $0.merge(merged, into: survivor) }
    }

    private var canRefinalize: Bool {
        guard live == nil, case .available = audio else { return false }
        return true
    }

    private func refinalize(in language: Language) {
        player?.pause()
        library.refinalize(transcript, language: language, speakerCount: transcript.speakerCount, undoManager: undoManager)
    }

    /// Choosing a number Finalizes again right away, to look for that many.
    private var speakerCount: Binding<Int?> {
        Binding(
            get: { transcript.speakerCount },
            set: { count in
                player?.pause()
                library.refinalize(transcript, language: transcript.language, speakerCount: count, undoManager: undoManager)
            }
        )
    }

    private var hasMe: Bool { transcript.libraryTracks.contains { $0.role == .me } }

    @ViewBuilder
    private func utteranceMenu(_ index: Int) -> some View {
        let current = transcript.utterances[index].speaker
        Menu("Reassign To") {
            ForEach(transcript.speakers.filter { $0.id != current }) { speaker in
                Button(speaker.name) { correct("Reassign") { try $0.reassign(utterance: index, to: speaker.id) } }
            }
        }
        .disabled(transcript.speakers.count < 2)
        Button("Edit Text…") { editing = EditedUtterance(id: index) }
    }

    /// Applies a correction to the Transcript and saves it, undoably.
    private func correct(_ actionName: String, _ change: (inout Transcript) throws -> Void) {
        var corrected = transcript
        do {
            try change(&corrected)
        } catch {
            library.failure = "That correction can't be made: \(error)"
            return
        }
        guard corrected != transcript else { return }
        library.replace(transcript, with: corrected, actionName: actionName, undoManager: undoManager)
    }

    private func resolveAudio() {
        let source = library.audioSource(for: transcript.id)
        guard source != audio else { return }
        audio = source
        player?.pause()
        if case .available(let url) = source {
            player = TranscriptPlayer(url: url, transcript: transcript)
            // `-PlayMutedOnOpen YES` at launch plays the selected Transcript without sound, so a trial run can exercise
            // playback without clicking.
            if UserDefaults.standard.bool(forKey: "PlayMutedOnOpen") {
                player?.mute()
                player?.play(from: 0)
            }
        } else {
            player = nil
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(transcript.title).font(.title2.bold())
            Text([
                transcript.createdAt.formatted(date: .abbreviated, time: .shortened),
                transcript.language.name,
                Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)),
            ].joined(separator: " · "))
            .foregroundStyle(.secondary)
            if transcript.stage == .draft {
                DraftBadge(live: live)
                if isInterrupted {
                    recoveryButtons
                }
            }
            switch audio {
            case .available(let url):
                Button(url.lastPathComponent, systemImage: "doc") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                .buttonStyle(.link)
                .help("Show the Original File in Finder")
            case .missing:
                MissingOriginalBadge()
            case nil:
                EmptyView()
            }
        }
    }
}

/// Marks a Draft Transcript: live while its session records, Finalizing once it stops, or left unfinalized.
private struct DraftBadge: View {
    let live: LiveSessionState?

    var body: some View {
        HStack(spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.caption.bold())
                .foregroundStyle(color)
                .symbolEffect(.pulse, isActive: isRecording)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(color.opacity(0.15), in: Capsule())
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }

    private var isRecording: Bool {
        if case .recording = live { true } else { false }
    }

    private var title: String {
        switch live {
        case .recording: "Live — Draft"
        case .paused: "Paused — Draft"
        case .stopping: "Finalizing"
        case .finalizing(let progress): "Finalizing \(Int(progress * 100))%"
        case .idle, nil: "Draft"
        }
    }

    private var symbol: String {
        switch live {
        case .recording: "record.circle.fill"
        case .paused: "pause.circle.fill"
        case .stopping, .finalizing: "ellipsis.circle"
        case .idle, nil: "doc.badge.ellipsis"
        }
    }

    private var color: Color {
        switch live {
        case .recording: .red
        case .idle, nil: .orange
        case .paused, .stopping, .finalizing: .secondary
        }
    }

    private var detail: String {
        switch live {
        case .recording, .paused: "Utterances appear as people pause. Speakers are temporary until you stop and the session is Finalized."
        case .stopping, .finalizing: "Finding the Speakers and words again over the whole recording."
        case .idle, nil: "This Live Session was interrupted before it was Finalized. Recover Finalizes what was recorded."
        }
    }
}

private struct MissingOriginalBadge: View {
    var body: some View {
        HStack(spacing: 8) {
            Label("Missing original", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.bold())
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.orange.opacity(0.15), in: Capsule())
            Text("The Original File was deleted or moved to the Trash. The text stays, but it can't be played.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }
}

private struct PlaybackBar: View {
    let player: TranscriptPlayer

    var body: some View {
        HStack(spacing: 12) {
            Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                player.togglePlayback()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .font(.title3)
            .frame(width: 24)
            .keyboardShortcut(.space, modifiers: [])
            Text("\(Self.format(player.currentTime)) / \(Self.format(player.duration))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Spacer()
            Text("Click a word to play from it")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private static func format(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }
}

/// One Utterance as a single Text: each word is a link run that seeks to it, so a 10k-word Transcript stays one view
/// per Utterance rather than one per word.
private struct UtteranceRow: View {
    let utterance: Utterance
    let speaker: Speaker?
    /// A Draft knows only which track an Utterance came from, so the Source App's voices share one provisional
    /// "Speaker" until Finalize tells them apart.
    let isDraft: Bool
    let isPlayable: Bool
    let currentWord: Int?
    let isEdited: Bool
    let canCorrect: Bool
    let rename: (Speaker.ID, String) -> Void
    let resolveSuggestion: (Speaker.ID, _ accept: Bool) -> Void
    @State private var renaming = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(timestamp)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
                .help(isPlayable ? "Play from here" : "")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let speaker {
                        Button(isDraft && speaker.role == .diarized ? "Speaker" : speaker.name) { renaming = true }
                            .buttonStyle(.plain)
                            .font(.caption.bold())
                            .foregroundStyle(speaker.color)
                            .disabled(!canCorrect)
                            .help(canCorrect ? "Rename this Speaker" : "")
                            .popover(isPresented: $renaming, arrowEdge: .bottom) {
                                SpeakerLabelField(speaker: speaker) { label in
                                    rename(speaker.id, label)
                                    renaming = false
                                }
                                .frame(width: 200)
                                .padding(12)
                            }
                        if speaker.isLabelSuggested, canCorrect {
                            SuggestedLabelButtons(speaker: speaker) { resolveSuggestion(speaker.id, $0) }
                        }
                    }
                    if isEdited {
                        Text("Edited")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .help("You edited this text, so playback starts at the utterance rather than a word")
                    }
                }
                Text(text).textSelection(.enabled)
            }
        }
        .tint(.primary)
    }

    private var timestamp: AttributedString {
        var timestamp = AttributedString(Duration.seconds(utterance.start).formatted(.time(pattern: .minuteSecond)))
        if isPlayable { timestamp.link = SeekLink.url(utterance.start) }
        return timestamp
    }

    private var text: AttributedString {
        guard isPlayable else { return AttributedString(utterance.text) }
        guard !utterance.words.isEmpty else {
            var text = AttributedString(utterance.text)
            text.link = SeekLink.url(utterance.start)
            return text
        }
        var text = AttributedString()
        for (index, word) in utterance.words.enumerated() {
            if index > 0 { text += AttributedString(" ") }
            var run = AttributedString(word.text)
            run.link = SeekLink.url(word.start)
            if index == currentWord { run.backgroundColor = .accentColor.opacity(0.4) }
            text += run
        }
        return text
    }
}

/// Words link to their start time; the view's OpenURLAction turns the link into a seek.
private enum SeekLink {
    static let scheme = "escriba-seek"

    static func url(_ time: TimeInterval) -> URL {
        URL(string: "\(scheme):\(time)")!
    }

    static func time(_ url: URL) -> TimeInterval? {
        guard url.scheme == scheme else { return nil }
        return TimeInterval(url.absoluteString.dropFirst(scheme.count + 1))
    }
}
