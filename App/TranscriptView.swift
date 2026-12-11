import AppKit
import EscribaCore
import SwiftUI

struct TranscriptView: View {
    let transcript: Transcript
    @Environment(LibraryModel.self) private var library
    /// Nil until resolved, so the badge doesn't flash before the Original File is found.
    @State private var audio: AudioSource?
    @State private var player: TranscriptPlayer?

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
                    UtteranceRow(
                        utterance: transcript.utterances[index],
                        speaker: transcript.speaker(transcript.utterances[index].speaker),
                        isPlayable: player != nil,
                        currentWord: player?.currentWord.flatMap { $0.utterance == index ? $0.word : nil }
                    )
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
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
        .toolbar {
            Menu("Export", systemImage: "square.and.arrow.up") {
                ForEach(ExportFormat.allCases, id: \.self) { format in
                    Button("\(format.displayName)…") { library.export(transcript, as: format) }
                }
            }
            .help("Export this Transcript to a file")
        }
        .task(id: transcript.id) {
            player?.pause()
            player = nil
            audio = nil
            resolveAudio()
        }
        // The Original File may have been moved, deleted or put back while Escriba was in the background.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            resolveAudio()
        }
        .onDisappear { player?.pause() }
    }

    private func resolveAudio() {
        let source = library.audioSource(for: transcript.id)
        guard source != audio else { return }
        audio = source
        player?.pause()
        if case .available(let url) = source {
            player = TranscriptPlayer(url: url, transcript: transcript)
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
                Duration.seconds(transcript.duration).formatted(.time(pattern: .minuteSecond)),
            ].joined(separator: " · "))
            .foregroundStyle(.secondary)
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
    let isPlayable: Bool
    let currentWord: Int?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(timestamp)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
                .help(isPlayable ? "Play from here" : "")
            VStack(alignment: .leading, spacing: 2) {
                if let speaker {
                    Text(speaker.name).font(.caption.bold()).foregroundStyle(speaker.color)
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

private extension Speaker {
    var color: Color { Color(hue: hue, saturation: 0.7, brightness: 0.8) }
}
