import Foundation
import os
import Synchronization

/// What a Live Session needs to build its Draft Transcript.
public struct Drafting: Sendable {
    let voiceActivity: any VoiceActivityDetector
    let transcriber: @Sendable () async throws -> (any Transcriber)?

    /// `transcriber` may wait for the model to load; nil means there is none, and the session goes without a draft.
    public init(voiceActivity: any VoiceActivityDetector, transcriber: @escaping @Sendable () async throws -> (any Transcriber)?) {
        self.voiceActivity = voiceActivity
        self.transcriber = transcriber
    }
}

/// Builds the Draft Transcript of a running Live Session. Each track is cut into Utterances as it is heard, and each
/// Utterance is transcribed when it ends, one at a time across both tracks, so the GPU is idle between Utterances.
/// The microphone's Utterances are **Me**'s, less any **Echo** of the Source App's; the Source App's go to one
/// temporary Speaker until Finalize.
/// If the voice activity model or the transcriber can't be had, the session goes on without a draft.
final class LiveDraft: Sendable {
    /// An Utterance that joined the Draft Transcript.
    struct Update: Sendable {
        let draft: Transcript
        /// As heard: Echo of the Source App may have taken part of a microphone Utterance out of `draft`.
        let utterance: Utterance
        /// How long after its speech ended the Utterance arrived; nil when a pause or Stop ended it.
        let latency: Duration?
    }

    static let me = Speaker(id: 1, role: .me)
    static let sourceAppSpeaker = Speaker(id: 2, role: .diarized)
    fileprivate static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "live-session")

    let microphone: Feed
    let sourceApp: Feed
    private let spoken: AsyncStream<Spoken>.Continuation
    private let listening: [Task<Void, Never>]
    private let transcribing: Task<Transcript, Never>

    /// `draft` is the Draft Transcript to build on. `deliver` gets each Update in turn; the next waits for it.
    init(_ drafting: Drafting, draft: Transcript, deliver: @escaping @Sendable (Update) async -> Void) {
        let microphone = Feed(speaker: Self.me)
        let sourceApp = Feed(speaker: Self.sourceAppSpeaker)
        let (utterances, spoken) = AsyncStream<Spoken>.makeStream()
        let shutoff = Shutoff(feeds: [microphone, sourceApp], spoken: spoken)
        self.microphone = microphone
        self.sourceApp = sourceApp
        self.spoken = spoken
        listening = [microphone, sourceApp].map { feed in
            Task { await Self.listen(to: feed, drafting: drafting, shutoff: shutoff) }
        }
        transcribing = Task {
            await Self.transcribe(utterances, into: draft, drafting: drafting, shutoff: shutoff, deliver: deliver)
        }
    }

    /// Call once both sources have stopped. Each track's Utterance in progress ends, and both tracks continue from the
    /// end of the longer one, where `TrackRecorder.alignEnds` pads them to.
    func pause() {
        let resume = max(microphone.received, sourceApp.received)
        microphone.pause(resumingAt: resume)
        sourceApp.pause(resumingAt: resume)
    }

    /// Call once both sources have stopped. Ends each track's Utterance in progress, waits until every Utterance is
    /// transcribed and delivered, and returns the Draft Transcript.
    func finish() async -> Transcript {
        microphone.finish()
        sourceApp.finish()
        for task in listening { await task.value }
        spoken.finish()
        return await transcribing.value
    }

    private static func listen(to feed: Feed, drafting: Drafting, shutoff: Shutoff) async {
        let detector = drafting.voiceActivity
        var cutter = TrackCutter(speaker: feed.speaker)
        do {
            var listener = try await detector.listener()
            func flush(resumingAt resume: Int) async throws {
                if let frame = cutter.nextFrame(length: detector.frameLength, partial: true) {
                    let probability = try await listener.speechProbability(frame)
                    if let spoken = cutter.handle(frame, probability: probability, timed: false) { shutoff.spoken.yield(spoken) }
                }
                if let spoken = cutter.pause(resumingAt: resume) { shutoff.spoken.yield(spoken) }
            }
            for await event in feed.events {
                guard !shutoff.isOff else { return }
                switch event {
                case .samples(let samples, let arrived):
                    cutter.receive(samples, arrivedAt: arrived)
                    while let frame = cutter.nextFrame(length: detector.frameLength, partial: false) {
                        let probability = try await listener.speechProbability(frame)
                        if let spoken = cutter.handle(frame, probability: probability, timed: true) { shutoff.spoken.yield(spoken) }
                    }
                case .pause(let resume):
                    try await flush(resumingAt: resume)
                    listener = try await detector.listener()
                }
            }
            guard !shutoff.isOff else { return }
            try await flush(resumingAt: cutter.received)
        } catch {
            shutoff.turnOff("voice activity failed: \(error)")
        }
    }

    private static func transcribe(
        _ utterances: AsyncStream<Spoken>,
        into draft: Transcript,
        drafting: Drafting,
        shutoff: Shutoff,
        deliver: @Sendable (Update) async -> Void
    ) async -> Transcript {
        var draft = draft
        // Me's Utterances as heard, before the Echo of the Source App's is taken out of them.
        var heardByMicrophone = draft.utterances.filter { $0.speaker == Self.me.id }
        var heardFromSourceApp = draft.utterances.filter { $0.speaker != Self.me.id }
        let transcriber: any Transcriber
        do {
            guard let resolved = try await drafting.transcriber() else {
                shutoff.turnOff("no transcriber")
                return draft
            }
            transcriber = resolved
        } catch {
            shutoff.turnOff("the transcriber failed to load: \(error)")
            return draft
        }
        for await spoken in utterances where !shutoff.isOff {
            let transcription: Transcription
            do {
                transcription = try await transcriber.transcribe(spoken.samples, language: draft.language)
            } catch {
                log.error("Draft Utterance failed to transcribe: \(error, privacy: .public)")
                continue
            }
            let text = transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let start = Double(spoken.range.lowerBound) / AudioTrack.sampleRate
            let utterance = Utterance(
                speaker: spoken.speaker.id,
                start: start,
                end: Double(spoken.range.upperBound) / AudioTrack.sampleRate,
                text: text,
                words: transcription.words.map { TimedWord(text: $0.text, start: $0.start + start, end: $0.end + start) }
            )
            let previous = draft
            if spoken.speaker.role == .me {
                heardByMicrophone.append(utterance)
            } else {
                heardFromSourceApp.append(utterance)
                draft.insertDraft(utterance, by: spoken.speaker)
            }
            draft.replaceDraftUtterances(of: Self.me, with: EchoFilter.removingEcho(from: heardByMicrophone, system: heardFromSourceApp))
            guard draft != previous else { continue }
            await deliver(Update(draft: draft, utterance: utterance, latency: spoken.speechEnded.map { .now - $0 }))
        }
        return draft
    }
}

/// One track's samples on their way from its audio thread to the draft.
final class Feed: Sendable {
    enum Event: Sendable {
        case samples([Float], arrived: ContinuousClock.Instant)
        case pause(resumingAt: Int)
    }

    let speaker: Speaker
    let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation
    private let count = Atomic<Int>(0)

    init(speaker: Speaker) {
        self.speaker = speaker
        (events, continuation) = AsyncStream.makeStream()
    }

    /// Every sample appended so far, on the track's timeline.
    var received: Int { count.load(ordering: .relaxed) }

    /// Called on the audio thread, so it never waits.
    func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        count.add(samples.count, ordering: .relaxed)
        continuation.yield(.samples(samples, arrived: .now))
    }

    func pause(resumingAt resume: Int) {
        count.store(resume, ordering: .relaxed)
        continuation.yield(.pause(resumingAt: resume))
    }

    func finish() {
        continuation.finish()
    }
}

/// An Utterance cut from a track, waiting to be transcribed.
struct Spoken: Sendable {
    let speaker: Speaker
    let range: Range<Int>
    let samples: [Float]
    /// When its speech ended, as heard; nil when a pause or Stop ended it.
    let speechEnded: ContinuousClock.Instant?
}

/// Turns drafting off for the rest of the session, once: nothing more is cut or transcribed.
private final class Shutoff: Sendable {
    let spoken: AsyncStream<Spoken>.Continuation
    private let feeds: [Feed]
    private let off = Atomic<Bool>(false)

    init(feeds: [Feed], spoken: AsyncStream<Spoken>.Continuation) {
        self.feeds = feeds
        self.spoken = spoken
    }

    var isOff: Bool { off.load(ordering: .relaxed) }

    func turnOff(_ reason: String) {
        guard !off.exchange(true, ordering: .relaxed) else { return }
        LiveDraft.log.error("Live Session goes on without a Draft Transcript: \(reason, privacy: .public)")
        for feed in feeds { feed.finish() }
        spoken.finish()
    }
}

/// One track's audio from the start of its next possible Utterance, cut into frames for the segmenter.
struct TrackCutter {
    let speaker: Speaker
    private var segmenter = UtteranceSegmenter()
    private var audio: [Float] = []
    private var audioStart = 0
    private var latestArrival: (end: Int, at: ContinuousClock.Instant)?

    init(speaker: Speaker) {
        self.speaker = speaker
    }

    var received: Int { audioStart + audio.count }

    mutating func receive(_ samples: [Float], arrivedAt arrived: ContinuousClock.Instant) {
        audio += samples
        latestArrival = (received, arrived)
    }

    /// The next frame the segmenter hasn't heard: `length` samples, or with `partial`, whatever is left.
    func nextFrame(length: Int, partial: Bool) -> [Float]? {
        let available = received - segmenter.position
        guard available >= length || (partial && available > 0) else { return nil }
        let from = segmenter.position - audioStart
        return Array(audio[from..<from + min(length, available)])
    }

    /// `timed` stamps when the speech ended, from when its samples arrived.
    mutating func handle(_ frame: [Float], probability: Float, timed: Bool) -> Spoken? {
        let loudness = (frame.reduce(0) { $0 + $1 * $1 } / Float(frame.count)).squareRoot()
        let boundary = segmenter.handle(.init(probability: probability, loudness: loudness, sampleCount: frame.count))
        let spoken = boundary.map { cut($0, timed: timed) }
        let unreachable = segmenter.earliestRetained - audioStart
        if unreachable > 0 {
            audio.removeFirst(unreachable)
            audioStart += unreachable
        }
        return spoken
    }

    mutating func pause(resumingAt resume: Int) -> Spoken? {
        let spoken = segmenter.pause(resumingAt: resume).map { cut($0, timed: false) }
        audio = []
        audioStart = resume
        latestArrival = nil
        return spoken
    }

    private func cut(_ boundary: UtteranceSegmenter.Boundary, timed: Bool) -> Spoken {
        let ended = latestArrival.flatMap { latest in
            timed ? latest.at - .seconds(Double(latest.end - boundary.speechEnd) / AudioTrack.sampleRate) : nil
        }
        return Spoken(
            speaker: speaker,
            range: boundary.range,
            samples: Array(audio[(boundary.range.lowerBound - audioStart)..<(boundary.range.upperBound - audioStart)]),
            speechEnded: ended
        )
    }
}
