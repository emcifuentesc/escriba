#!/usr/bin/env swift
// Regenerates the synthetic golden-audio fixtures next to this script from the scripts below, with the system voices
// that ship with macOS. Run from anywhere: `swift Packages/EscribaCore/Tests/GoldenAudio/generate.swift`, or name the
// fixtures to regenerate only those: `swift Packages/EscribaCore/Tests/GoldenAudio/generate.swift echo`.
// Each fixture is a 16 kHz mono AAC file, its expected text (`.txt`), and what the suite asserts about it (`.json`).
// The voices change between macOS releases, so regenerated audio differs a little; rerun the suite after regenerating.

import AVFoundation
import Foundation

let sampleRate = 16_000.0
let directory = URL(filePath: #filePath).deletingLastPathComponent()
let requested = Set(CommandLine.arguments.dropFirst())

func isRequested(_ name: String) -> Bool {
    requested.isEmpty || requested.contains(name)
}

struct Line {
    let voice: String
    let text: String
}

struct Fixture {
    let name: String
    let language: String
    let maxWER: Double
    let lines: [Line]
    /// Between lines. Shorter than Finalize's 0.8 s Utterance pause, so a change of Speaker has to come from diarization.
    var gap = 0.4
}

let samantha = "Samantha"
let daniel = "Daniel"
let karen = "Karen"
let paulina = "Paulina"
let reed = "Reed (Spanish (Spain))"

let fixtures = [
    Fixture(name: "conversation-en", language: "en", maxWER: 0.1, lines: [
        Line(voice: samantha, text: "Good morning. Did you get a chance to look at the draft I sent over yesterday?"),
        Line(voice: daniel, text: "I did. The structure works well, but the introduction feels a little long."),
        Line(voice: samantha, text: "That's fair. I can cut the second paragraph and move the example into the appendix."),
        Line(voice: daniel, text: "Good idea. Can you also check the chart on the third page? The labels overlap."),
        Line(voice: samantha, text: "Sure. I'll fix the labels and send you a new version before lunch."),
        Line(voice: daniel, text: "Perfect. After that, let's ask the design team for feedback on the cover."),
        Line(voice: samantha, text: "Sounds good. I'll set up a short meeting with them on Thursday afternoon."),
        Line(voice: daniel, text: "Thanks. That should give us enough time to finish everything by Friday."),
    ]),
    Fixture(name: "conversation-es", language: "es", maxWER: 0.15, lines: [
        Line(voice: paulina, text: "Hola, ¿qué tal el viaje a Valencia?"),
        Line(voice: reed, text: "Muy bien, gracias. Hizo buen tiempo y la comida estaba buenísima."),
        Line(voice: paulina, text: "Me alegro. ¿Pudiste visitar el mercado central?"),
        Line(voice: reed, text: "Sí, fuimos el sábado por la mañana y compramos fruta y queso."),
        Line(voice: paulina, text: "Qué envidia. Yo tengo que ir el mes que viene por trabajo."),
        Line(voice: reed, text: "Entonces te recomiendo pasear por la playa al atardecer."),
    ]),
    // One voice speaks a single 5 s turn, then another speaks for 20 s: the first voice has too little speech to
    // survive clustering unless the diarizer embeds it densely enough.
    Fixture(name: "short-turn-en", language: "en", maxWER: 0.1, lines: [
        Line(voice: karen, text: "Welcome back, everyone. We have a big night ahead of us, so let's get started."),
        Line(voice: daniel, text: "Thank you. Our first match brings two newcomers to the ring tonight."),
        Line(voice: daniel, text: "In the blue corner, from the north side of town, a fighter with three straight wins."),
        Line(voice: daniel, text: "And in the red corner, the challenger who trained all summer for this moment."),
        Line(voice: daniel, text: "The referee checks both gloves, and the crowd is already on its feet."),
    ]),
    Fixture(name: "dictation-en", language: "en", maxWER: 0.1, lines: [
        Line(voice: samantha, text: "Please remind me to call the dentist tomorrow morning and to buy fresh bread on the way home."),
    ]),
]

/// The Echo case: what the Source App plays, and what the microphone hears, which is Me plus the Source App coming
/// back out of the speakers, quieter and a little late. At the end Me talks over the Source App's last line.
let echoLines = [
    Line(voice: karen, text: "Thanks for joining. Let's review the plan for the spring campaign."),
    Line(voice: daniel, text: "Sure, I have the latest results from marketing ready to share."),
    Line(voice: karen, text: "Great. We need to decide whether to spend more on video or on radio."),
    Line(voice: daniel, text: "I think video reached more people last year, so I would start there."),
    Line(voice: karen, text: "Agreed. Please send me a short summary after the call."),
]
let me = daniel
let meOverLastLine = Line(voice: daniel, text: "Of course, I will write it up tonight.")
let meOverLastLineStart = 1.0
let echoGain: Float = 0.3
let echoDelay = 0.05

/// `say` now and then hangs without writing anything, so a run that takes too long is killed and tried again.
func speak(_ line: Line, attempts: Int = 3) throws -> [Float] {
    let url = FileManager.default.temporaryDirectory.appending(path: "golden-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let say = Process()
    say.executableURL = URL(filePath: "/usr/bin/say")
    say.arguments = ["-v", line.voice, "-o", url.path, "--file-format=WAVE", "--data-format=LEF32@16000", line.text]
    try say.run()
    let deadline = Date.now.addingTimeInterval(30)
    while say.isRunning, Date.now < deadline {
        Thread.sleep(forTimeInterval: 0.1)
    }
    if say.isRunning {
        say.terminate()
        guard attempts > 1 else { throw GenerateError.say(line.voice) }
        return try speak(line, attempts: attempts - 1)
    }
    guard say.terminationStatus == 0 else { throw GenerateError.say(line.voice) }
    let file = try AVAudioFile(forReading: url)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

enum GenerateError: Error {
    case say(String)
}

func silence(_ seconds: Double) -> [Float] {
    [Float](repeating: 0, count: Int(seconds * sampleRate))
}

func writeAAC(_ samples: [Float], to url: URL) throws {
    try? FileManager.default.removeItem(at: url)
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
    let file = try AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
    ])
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
    buffer.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
    try file.write(from: buffer)
}

struct Expectations: Encodable {
    struct Turn: Encodable {
        let start: Double
        let speaker: Int
    }

    let language: String
    let maxWER: Double
    let speakers: Int
    let turns: [Turn]
}

func writeJSON(_ expectations: Expectations, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(expectations).write(to: url)
}

func text(_ lines: [Line]) -> String {
    lines.map(\.text).joined(separator: " ") + "\n"
}

for fixture in fixtures where isRequested(fixture.name) {
    let voices = fixture.lines.map(\.voice).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    var samples = silence(0.3)
    var turns: [Expectations.Turn] = []
    for line in fixture.lines {
        turns.append(Expectations.Turn(start: (Double(samples.count) / sampleRate * 100).rounded() / 100, speaker: voices.firstIndex(of: line.voice)!))
        samples += try speak(line) + silence(fixture.gap)
    }
    try writeAAC(samples, to: directory.appending(path: "\(fixture.name).m4a"))
    try text(fixture.lines).write(to: directory.appending(path: "\(fixture.name).txt"), atomically: true, encoding: .utf8)
    try writeJSON(
        Expectations(language: fixture.language, maxWER: fixture.maxWER, speakers: voices.count, turns: turns),
        to: directory.appending(path: "\(fixture.name).json")
    )
    print("\(fixture.name): \(String(format: "%.1f", Double(samples.count) / sampleRate)) s, \(voices.count) voices")
}

if isRequested("echo") {
    let echo = directory.appending(path: "echo", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: echo, withIntermediateDirectories: true)
    var source = silence(0.3)
    var microphone = silence(0.3)
    var lastLineStart = 0
    for line in echoLines {
        let speech = try speak(line) + silence(0.6)
        if line.voice == me {
            source += silence(Double(speech.count) / sampleRate)
            microphone += speech
        } else {
            lastLineStart = source.count
            source += speech
            microphone += silence(Double(speech.count) / sampleRate)
        }
    }
    let over = try speak(meOverLastLine)
    let overStart = lastLineStart + Int(meOverLastLineStart * sampleRate)
    let length = max(source.count, overStart + over.count) + Int(0.6 * sampleRate)
    source += silence(Double(length - source.count) / sampleRate)
    microphone += silence(Double(length - microphone.count) / sampleRate)
    for (index, sample) in over.enumerated() {
        microphone[overStart + index] += sample
    }
    let delay = Int(echoDelay * sampleRate)
    for index in delay..<microphone.count {
        microphone[index] += echoGain * source[index - delay]
    }
    try writeAAC(source, to: echo.appending(path: "source-app.m4a"))
    try writeAAC(microphone, to: echo.appending(path: "microphone.m4a"))
    try text(echoLines.filter { $0.voice != me }).write(to: echo.appending(path: "source-app.txt"), atomically: true, encoding: .utf8)
    try text(echoLines.filter { $0.voice == me } + [meOverLastLine]).write(to: echo.appending(path: "me.txt"), atomically: true, encoding: .utf8)
    print("echo: \(String(format: "%.1f", Double(source.count) / sampleRate)) s, Me over the last line from \(String(format: "%.1f", Double(overStart) / sampleRate)) s")
}
