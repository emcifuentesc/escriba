import Foundation

/// A re-Finalized Transcript and the corrections it could not carry over from the prior one.
public struct Refinalization: Sendable, Equatable {
    public let transcript: Transcript
    /// When not empty, the user must accept losing these before `transcript` replaces the prior one.
    public let lost: [LostCorrection]

    public init(transcript: Transcript, lost: [LostCorrection]) {
        self.transcript = transcript
        self.lost = lost
    }
}

/// A correction of the prior Transcript that has no safe place in the re-Finalized one.
public enum LostCorrection: Sendable, Equatable, CustomStringConvertible {
    /// No new Speaker sounds like the labeled one.
    case label(String)
    /// No new Speaker sounds like the merged one, so its Utterances may come back under a Speaker of their own.
    case merge(speaker: String, into: String)
    /// The target Speaker wasn't found, or the new Utterances there don't line up with the reassigned one.
    case reassignment(at: TimeInterval, to: String)
    /// The language changed, or the new Utterances there don't line up with the edited one.
    case textEdit(at: TimeInterval, text: String)

    public var description: String {
        switch self {
        case .label(let label): "Speaker Label “\(label)”"
        case .merge(let speaker, let into): "\(speaker) merged into \(into)"
        case .reassignment(let time, let speaker): "Utterance at \(Self.clock(time)) reassigned to \(speaker)"
        case .textEdit(let time, let text): "Text edit at \(Self.clock(time)): “\(text)”"
        }
    }

    private static func clock(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }
}

extension Refinalization {
    /// Carries `prior`'s corrections over to `fresh`, a new Finalize of the same recording. Applied when the pass
    /// finishes, so corrections made while it ran are carried too. See `CarryOver`.
    public init(carryingOver prior: Transcript, to fresh: Transcript) {
        self = CarryOver.apply(prior, to: fresh)
    }
}

/// Moves a prior Transcript's corrections onto a freshly Finalized one of the same recording.
///
/// Diarized Speakers are matched by voice: each new one joins the prior Speaker whose embedding, or the embedding of a
/// Speaker merged into it, is most similar (cosine) and at least `similarityThreshold`. **Me** is matched by role, since
/// it is the microphone track rather than a voice. That carries Speaker Labels and merges. Reassignments and text
/// edits are found by time: they apply to the new Utterances lying mostly inside their time range. Whatever can't be
/// placed this way is returned as lost rather than guessed.
enum CarryOver {
    static let similarityThreshold: Float = 0.7
    /// The share of a time range that must line up for a time-based correction to carry over.
    static let overlapShare = 0.5

    static func apply(_ prior: Transcript, to fresh: Transcript) -> Refinalization {
        var result = fresh
        var lost: [LostCorrection] = []
        let counterparts = matchSpeakers(prior, in: &result, lost: &lost)

        for speaker in prior.speakers {
            if let counterpart = counterparts[speaker.id] {
                result.carryLabel(of: speaker, to: counterpart)
            } else if let label = speaker.label, !speaker.isLabelSuggested {
                lost.append(.label(label))
            }
        }

        for reassignment in prior.corrections.reassignments {
            let targets = utterances(in: result, insideMostOf: reassignment.start...reassignment.end)
            guard let speaker = counterparts[reassignment.speaker], !targets.isEmpty else {
                lost.append(.reassignment(at: reassignment.start, to: prior.name(of: reassignment.speaker)))
                continue
            }
            for index in targets {
                try! result.reassign(utterance: index, to: speaker)
            }
        }

        for edit in prior.corrections.textEdits {
            // An edit can't be split between Utterances, so exactly one may take its place.
            let targets = utterances(in: result, insideMostOf: edit.start...edit.end)
            guard result.language == prior.language, targets.count == 1 else {
                lost.append(.textEdit(at: edit.start, text: edit.text))
                continue
            }
            try! result.editText(utterance: targets[0], text: edit.text)
        }

        return Refinalization(transcript: result, lost: lost)
    }

    /// Finds the new Speaker standing for each prior Speaker, merging new Speakers that match voices the user
    /// merged. Returns prior Speaker id → new Speaker id.
    private static func matchSpeakers(
        _ prior: Transcript,
        in result: inout Transcript,
        lost: inout [LostCorrection]
    ) -> [Speaker.ID: Speaker.ID] {
        struct Voice {
            let speaker: Speaker
            /// The prior Speaker this voice belongs to now: itself, or the one it was merged into.
            let owner: Speaker.ID
        }
        struct Match {
            let speaker: Speaker.ID
            let voice: Speaker.ID
            let similarity: Float
        }

        // Me is the microphone track's Speaker, not a voice: it matches by role, one Me for each Me track in order.
        var counterparts: [Speaker.ID: Speaker.ID] = [:]
        let priorMe = prior.speakers.filter { $0.role == .me }
        let freshMe = result.speakers.filter { $0.role == .me }
        for (old, new) in zip(priorMe, freshMe) {
            counterparts[old.id] = new.id
        }

        let voices = (prior.speakers.filter { $0.role == .diarized }).map { Voice(speaker: $0, owner: $0.id) }
            + prior.corrections.merges.map { Voice(speaker: $0.speaker, owner: $0.into) }

        var matches: [Speaker.ID: [Match]] = [:]
        for speaker in result.speakers where speaker.role == .diarized {
            guard let embedding = speaker.embedding else { continue }
            let best = voices.compactMap { voice -> (Voice, Float)? in
                guard let other = voice.speaker.embedding else { return nil }
                return (voice, cosineSimilarity(embedding, other))
            }.max { $0.1 < $1.1 }
            guard let (voice, similarity) = best, similarity >= similarityThreshold else { continue }
            matches[voice.owner, default: []].append(Match(speaker: speaker.id, voice: voice.speaker.id, similarity: similarity))
        }

        for owner in prior.speakers where owner.role == .diarized {
            let owner = owner.id
            guard let joined = matches[owner] else { continue }
            // The new Speaker that sounds like the prior Speaker itself stands for it; failing that, the closest one
            // that sounds like a voice merged into it.
            let direct = joined.filter { $0.voice == owner }
            let survivor = (direct.isEmpty ? joined : direct).max { $0.similarity < $1.similarity }!
            counterparts[owner] = survivor.speaker
            // Without a merge, two new Speakers both close to one prior Speaker are diarization's call, not the user's.
            guard joined.contains(where: { $0.voice != owner }) else { continue }
            for match in joined where match.speaker != survivor.speaker {
                try! result.merge(match.speaker, into: survivor.speaker)
            }
        }

        let matchedVoices = Set(matches.values.joined().map(\.voice))
        for merge in prior.corrections.merges where !matchedVoices.contains(merge.speaker.id) {
            lost.append(.merge(speaker: merge.speaker.name, into: prior.name(of: merge.into)))
        }
        return counterparts
    }

    /// Indices of the Utterances that lie mostly inside `range`, provided together they cover most of it.
    private static func utterances(in transcript: Transcript, insideMostOf range: ClosedRange<TimeInterval>) -> [Int] {
        let inside = transcript.utterances.indices.filter {
            let utterance = transcript.utterances[$0]
            return overlap(utterance, range) >= overlapShare * length(utterance.start...utterance.end)
        }
        let covered = inside.map { overlap(transcript.utterances[$0], range) }.reduce(0, +)
        return covered >= overlapShare * length(range) ? inside : []
    }

    private static func overlap(_ utterance: Utterance, _ range: ClosedRange<TimeInterval>) -> TimeInterval {
        max(0, min(utterance.end, range.upperBound) - max(utterance.start, range.lowerBound))
    }

    /// Never zero, so a zero-length Utterance still needs some overlap.
    private static func length(_ range: ClosedRange<TimeInterval>) -> TimeInterval {
        max(range.upperBound - range.lowerBound, 1e-6)
    }
}

func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
    guard a.count == b.count, !a.isEmpty else { return 0 }
    var dot: Float = 0, normA: Float = 0, normB: Float = 0
    for (x, y) in zip(a, b) {
        dot += x * y
        normA += x * x
        normB += y * y
    }
    guard normA > 0, normB > 0 else { return 0 }
    return dot / (normA.squareRoot() * normB.squareRoot())
}

private extension Transcript {
    func name(of id: Speaker.ID) -> String { (speaker(id) ?? Speaker(id: id)).name }
}
