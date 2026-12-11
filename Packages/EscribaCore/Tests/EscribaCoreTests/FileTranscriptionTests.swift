import AVFoundation
import Foundation
import Testing
@testable import EscribaCore

@Suite struct AudioDecoderTests {
    let folder = URL.temporaryDirectory.appending(path: "EscribaCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    @Test(arguments: [("wav", kAudioFormatLinearPCM), ("m4a", kAudioFormatMPEG4AAC)])
    func decodesStereo44kFilesTo16kMono(fileExtension: String, format: AudioFormatID) async throws {
        let url = folder.appending(path: "tone.\(fileExtension)")
        try writeTone(to: url, seconds: 3, format: format)

        let track = try await AudioDecoder.decode(url)

        #expect(abs(track.samples.count - 3 * 16_000) < 16_000 / 10)
        let peak = track.samples.map(abs).max() ?? 0
        #expect(peak > 0.2 && peak <= 1)
    }

    @Test func corruptFileIsUnreadable() async throws {
        let url = folder.appending(path: "broken.mp3")
        try Data((0..<4096).map { UInt8($0 % 7) }).write(to: url)

        await #expect(throws: AudioDecoderError.self) { try await AudioDecoder.decode(url) }
    }

    @Test func textFileIsUnreadableWithAClearMessage() async throws {
        let url = folder.appending(path: "notes.txt")
        try Data("not audio".utf8).write(to: url)

        let error = await #expect(throws: AudioDecoderError.self) { try await AudioDecoder.decode(url) }
        #expect(error?.localizedDescription.contains("notes.txt") == true)
    }

    @Test func missingFileIsUnreadable() async throws {
        await #expect(throws: AudioDecoderError.self) {
            try await AudioDecoder.decode(folder.appending(path: "gone.wav"))
        }
    }
}

@Suite struct OriginalFileTests {
    @Test func bookmarkFollowsTheFileWhenItIsRenamedAndIsNilOnceDeleted() throws {
        let folder = URL.temporaryDirectory.appending(path: "EscribaCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appending(path: "meeting.wav")
        try Data("audio".utf8).write(to: original)

        let bookmark = try OriginalFile.bookmark(original)
        let renamed = folder.appending(path: "meeting renamed.wav")
        try FileManager.default.moveItem(at: original, to: renamed)

        #expect(OriginalFile.resolve(bookmark)?.url.resolvingSymlinksInPath() == renamed.resolvingSymlinksInPath())
        try FileManager.default.removeItem(at: renamed)
        #expect(OriginalFile.resolve(bookmark) == nil)
    }
}

@Suite struct FileTranscriptionTests {
    @Test func transcribesAFileIntoATranscriptThatPointsAtTheOriginalFile() async throws {
        let folder = URL.temporaryDirectory.appending(path: "EscribaCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "Standup.wav")
        try writeTone(to: url, seconds: 2, format: kAudioFormatLinearPCM)
        let transcriber = WordSampleTranscriber()

        let transcript = try await FileTranscription(transcriber: transcriber, diarizer: OneVoiceDiarizer()).run(url)

        #expect(transcript.title == "Standup")
        #expect(transcript.language == .auto)
        #expect(transcriber.chunkLengths.reduce(0, +) > 31_000)
        let bookmark = try #require(transcript.originalFileBookmark)
        #expect(OriginalFile.resolve(bookmark)?.url.resolvingSymlinksInPath() == url.resolvingSymlinksInPath())
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Standup.wav"])
    }
}

/// A 440 Hz stereo tone at 44.1 kHz.
func writeTone(to url: URL, seconds: Double, format: AudioFormatID) throws {
    let processing = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
    var settings: [String: Any] = [AVFormatIDKey: format, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2]
    if format == kAudioFormatLinearPCM { settings[AVLinearPCMBitDepthKey] = 16 }
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let frames = AVAudioFrameCount(seconds * 44_100)
    let buffer = AVAudioPCMBuffer(pcmFormat: processing, frameCapacity: frames)!
    buffer.frameLength = frames
    for channel in 0..<2 {
        let data = buffer.floatChannelData![channel]
        for i in 0..<Int(frames) { data[i] = 0.5 * sin(2 * .pi * 440 * Float(i) / 44_100) }
    }
    try file.write(from: buffer)
}
