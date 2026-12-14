import Foundation

/// A person the user has labeled: every voice embedding of a diarized Speaker carrying their Speaker Label as the
/// user's own, across the Library. Nothing stores it: it is read from the Transcripts, so labeling, renaming,
/// clearing, **Merge Speakers** and **Reassign** keep it current by themselves.
public struct KnownVoice: Sendable, Equatable, Identifiable {
    /// One labeled Speaker's voice, or the voice of a Speaker merged into it.
    public struct Sample: Sendable, Equatable {
        public let transcript: Transcript.ID
        public let embedding: [Float]
    }

    public let label: String
    public let samples: [Sample]

    public var id: String { label }

    /// How many Transcripts the voice was labeled in.
    public var transcriptCount: Int { Set(samples.map(\.transcript)).count }

    /// The cosine distance of a voice embedding to this voice's nearest sample from another Transcript, or nil when
    /// it has none there. A Transcript's own Speakers are never evidence for its other Speakers.
    func distance(to embedding: [Float], outside transcript: Transcript.ID) -> Float? {
        samples.filter { $0.transcript != transcript }.map { cosineDistance(embedding, $0.embedding) }.min()
    }

    /// Every Known Voice in `transcripts`, ordered by label. Only Finalized Transcripts count, and only diarized
    /// Speakers the user labeled (a suggestion counts once accepted) whose voice wasn't forgotten. Labels differing
    /// only in case are one person, named as in the most recent Transcript that labels them.
    public static func all(in transcripts: [Transcript]) -> [KnownVoice] {
        var voices: [String: (label: String, labeledAt: Date, samples: [Sample])] = [:]
        for transcript in transcripts where transcript.stage == .finalized {
            for speaker in transcript.speakers {
                guard speaker.role == .diarized, !speaker.isLabelSuggested, !speaker.isVoiceForgotten,
                      let label = speaker.label else { continue }
                var voice = voices[label.voiceKey] ?? (label, transcript.createdAt, [])
                if transcript.createdAt > voice.labeledAt {
                    voice.label = label
                    voice.labeledAt = transcript.createdAt
                }
                let merged = transcript.corrections.merges.filter { $0.into == speaker.id }.map(\.speaker)
                for embedding in ([speaker] + merged).compactMap(\.embedding) {
                    voice.samples.append(Sample(transcript: transcript.id, embedding: embedding))
                }
                voices[label.voiceKey] = voice
            }
        }
        return voices.values.map { KnownVoice(label: $0.label, samples: $0.samples) }
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    /// The largest cosine distance at which a Speaker is taken for a Known Voice. On the golden-audio fixtures
    /// (`KnownVoiceThresholdTests`) the same voice in two recordings measured 0.04 and 0.11, and the closest two
    /// different voices 0.36, so this sits between them with room on both sides. Those are synthetic voices, steadier
    /// than people on different microphones, so revisit it against real recordings.
    public static let threshold: Float = 0.25
}

extension Transcript {
    /// Suggests a Speaker Label for each diarized Speaker that has none and sounds like a Known Voice, within
    /// `KnownVoice.threshold`. Closest pairs win first, and each label goes to at most one Speaker, never one a
    /// Speaker here already carries or one the user rejected for that Speaker, whatever the case. **Me** is never matched. A Draft
    /// Transcript is returned as it is, since its Speakers are temporary.
    public func suggestingLabels(from knownVoices: [KnownVoice], threshold: Float = KnownVoice.threshold) -> Transcript {
        guard stage == .finalized else { return self }
        struct Candidate {
            let speaker: Int
            let label: String
            let distance: Float
        }
        var taken = Set(speakers.compactMap(\.label?.voiceKey))
        let candidates = speakers.indices.flatMap { index -> [Candidate] in
            let speaker = speakers[index]
            guard speaker.role == .diarized, speaker.label == nil, let embedding = speaker.embedding else { return [] }
            return knownVoices.compactMap { voice in
                guard !taken.contains(voice.label.voiceKey),
                      !speaker.rejectedLabels.contains(where: { $0.voiceKey == voice.label.voiceKey }),
                      let distance = voice.distance(to: embedding, outside: id), distance <= threshold else { return nil }
                return Candidate(speaker: index, label: voice.label, distance: distance)
            }
        }

        var result = self
        var labeled = Set<Int>()
        for candidate in candidates.sorted(by: { $0.distance < $1.distance }) {
            guard !labeled.contains(candidate.speaker), !taken.contains(candidate.label.voiceKey) else { continue }
            result.speakers[candidate.speaker].label = candidate.label
            result.speakers[candidate.speaker].isLabelSuggested = true
            labeled.insert(candidate.speaker)
            taken.insert(candidate.label.voiceKey)
        }
        return result
    }

    /// Forgets the Known Voices with these labels: the Speakers labeled so keep their labels but stop being Known
    /// Voices, and suggestions of these labels are withdrawn, whatever the case.
    public mutating func forgetVoices(_ labels: Set<String>) {
        let keys = Set(labels.map(\.voiceKey))
        for index in speakers.indices {
            guard let label = speakers[index].label, keys.contains(label.voiceKey) else { continue }
            if speakers[index].isLabelSuggested {
                speakers[index].label = nil
                speakers[index].isLabelSuggested = false
            } else {
                speakers[index].isVoiceForgotten = true
            }
        }
    }

    /// Takes over a prior Speaker's label and its Known Voice state for its re-Finalized counterpart.
    mutating func carryLabel(of prior: Speaker, to id: Speaker.ID) {
        guard let index = speakers.firstIndex(where: { $0.id == id }) else { return }
        speakers[index].label = prior.label
        speakers[index].isLabelSuggested = prior.isLabelSuggested
        speakers[index].rejectedLabels = prior.rejectedLabels
        speakers[index].isVoiceForgotten = prior.isVoiceForgotten
    }
}

extension String {
    /// Speaker Labels differing only in case name the same Known Voice.
    var voiceKey: String { folding(options: .caseInsensitive, locale: nil) }
}

func cosineDistance(_ a: [Float], _ b: [Float]) -> Float {
    1 - cosineSimilarity(a, b)
}
