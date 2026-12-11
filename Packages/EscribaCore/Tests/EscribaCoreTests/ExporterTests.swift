import Foundation
import Testing
@testable import EscribaCore

@Suite struct ExporterTests {
    /// One unlabeled Speaker, word timestamps. The second Utterance is too long for one cue, the third too slow.
    static let solo = Transcript(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        title: "Standup",
        createdAt: Date(timeIntervalSince1970: 1_765_000_000),
        language: .english,
        speakers: [Speaker(id: 1)],
        utterances: [
            utterance(1, "Good morning everyone.", from: 0.5, step: 0.4),
            utterance(1, "Yesterday I finished the export feature and today I will write the subtitle tests for it before lunch.",
                      from: 4.25, step: 0.3),
            utterance(1, "So long and thanks.", from: 3_725.4, step: 2.5),
        ]
    )

    /// One labeled and one unlabeled Speaker, past the one-hour mark.
    static let duo = Transcript(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
        title: "Interview: Ana & Bo",
        createdAt: Date(timeIntervalSince1970: 1_765_000_000),
        language: .spanish,
        speakers: [Speaker(id: 1, label: "Ana", embedding: [0.25, -0.5]), Speaker(id: 2, embedding: [1, 0])],
        utterances: [
            utterance(1, "Hola, ¿qué tal?", from: 3_599.9, step: 0.5),
            utterance(2, "Bien, gracias. <Todo> en orden.", from: 3_602.0, step: 0.4),
        ]
    )

    /// Two Speakers, no word timestamps (languages the model can't time).
    static let untimed = Transcript(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
        title: "会議",
        createdAt: Date(timeIntervalSince1970: 1_765_000_000),
        language: .japanese,
        stage: .finalized,
        speakers: [Speaker(id: 1), Speaker(id: 2, label: "Kenji")],
        utterances: [
            Utterance(speaker: 1, start: 0, end: 30, text: "this chunk has no word timestamps so it becomes exactly one cue however long it is", words: []),
            Utterance(speaker: 2, start: 30, end: 41.5, text: "短い", words: []),
        ]
    )

    static func utterance(_ speaker: Speaker.ID, _ text: String, from start: TimeInterval, step: TimeInterval) -> Utterance {
        let words = text.split(separator: " ").enumerated().map { index, word in
            TimedWord(text: String(word), start: start + Double(index) * step, end: start + Double(index) * step + step * 0.8)
        }
        return Utterance(speaker: speaker, start: words[0].start, end: words[words.count - 1].end, text: text, words: words)
    }

    @Test func markdown() {
        #expect(Exporter.export(Self.solo, format: .markdown) == """
        # Standup

        **Speaker 1** [00:00:00]
        Good morning everyone.

        **Speaker 1** [00:00:04]
        Yesterday I finished the export feature and today I will write the subtitle tests for it before lunch.

        **Speaker 1** [01:02:05]
        So long and thanks.

        """)
        #expect(Exporter.export(Self.duo, format: .markdown) == """
        # Interview: Ana & Bo

        **Ana** [00:59:59]
        Hola, ¿qué tal?

        **Speaker 2** [01:00:02]
        Bien, gracias. <Todo> en orden.

        """)
    }

    @Test func plainText() {
        #expect(Exporter.export(Self.solo, format: .plainText) == """
        Standup

        Speaker 1 [00:00:00]
        Good morning everyone.

        Speaker 1 [00:00:04]
        Yesterday I finished the export feature and today I will write the subtitle tests for it before lunch.

        Speaker 1 [01:02:05]
        So long and thanks.

        """)
        #expect(Exporter.export(Self.untimed, format: .plainText) == """
        会議

        Speaker 1 [00:00:00]
        this chunk has no word timestamps so it becomes exactly one cue however long it is

        Kenji [00:00:30]
        短い

        """)
    }

    @Test func srtSingleSpeakerCutsCuesAtLineAndDurationLimits() {
        #expect(Exporter.export(Self.solo, format: .srt) == """
        1
        00:00:00,500 --> 00:00:01,620
        Good morning everyone.

        2
        00:00:04,250 --> 00:00:08,390
        Yesterday I finished the export feature
        and today I will write the subtitle tests

        3
        00:00:08,450 --> 00:00:09,590
        for it before lunch.

        4
        01:02:05,400 --> 01:02:12,400
        So long and

        5
        01:02:12,900 --> 01:02:14,900
        thanks.

        """)
    }

    @Test func srtMultiSpeakerPrefixesNames() {
        #expect(Exporter.export(Self.duo, format: .srt) == """
        1
        00:59:59,900 --> 01:00:01,300
        Ana: Hola, ¿qué tal?

        2
        01:00:02,000 --> 01:00:03,920
        Speaker 2: Bien, gracias. <Todo> en orden.

        """)
        #expect(Exporter.export(Self.untimed, format: .srt) == """
        1
        00:00:00,000 --> 00:00:30,000
        Speaker 1: this chunk has no word timestamps so it
        becomes exactly one cue however long it is

        2
        00:00:30,000 --> 00:00:41,500
        Kenji: 短い

        """)
    }

    @Test func vttSingleSpeaker() {
        #expect(Exporter.export(Self.solo, format: .vtt) == """
        WEBVTT

        00:00:00.500 --> 00:00:01.620
        Good morning everyone.

        00:00:04.250 --> 00:00:08.390
        Yesterday I finished the export feature
        and today I will write the subtitle tests

        00:00:08.450 --> 00:00:09.590
        for it before lunch.

        01:02:05.400 --> 01:02:12.400
        So long and

        01:02:12.900 --> 01:02:14.900
        thanks.

        """)
    }

    @Test func vttMultiSpeakerUsesVoiceTagsAndEscapes() {
        #expect(Exporter.export(Self.duo, format: .vtt) == """
        WEBVTT

        00:59:59.900 --> 01:00:01.300
        <v Ana>Hola, ¿qué tal?

        01:00:02.000 --> 01:00:03.920
        <v Speaker 2>Bien, gracias. &lt;Todo&gt; en orden.

        """)
        #expect(Exporter.export(Self.untimed, format: .vtt) == """
        WEBVTT

        00:00:00.000 --> 00:00:30.000
        <v Speaker 1>this chunk has no word timestamps so it
        becomes exactly one cue however long it is

        00:00:30.000 --> 00:00:41.500
        <v Kenji>短い

        """)
    }

    @Test func jsonIsTheFullTranscriptWithSortedKeys() throws {
        let json = Exporter.export(Self.untimed, format: .json)
        #expect(json == """
        {
          "corrections" : {
            "merges" : [

            ],
            "reassignments" : [

            ],
            "textEdits" : [

            ]
          },
          "createdAt" : "2025-12-06T05:46:40Z",
          "id" : "00000000-0000-0000-0000-000000000003",
          "language" : "ja",
          "libraryTracks" : [

          ],
          "speakers" : [
            {
              "id" : 1,
              "role" : "diarized"
            },
            {
              "id" : 2,
              "label" : "Kenji",
              "role" : "diarized"
            }
          ],
          "stage" : "finalized",
          "title" : "会議",
          "utterances" : [
            {
              "end" : 30,
              "speaker" : 1,
              "start" : 0,
              "text" : "this chunk has no word timestamps so it becomes exactly one cue however long it is",
              "words" : [

              ]
            },
            {
              "end" : 41.5,
              "speaker" : 2,
              "start" : 30,
              "text" : "短い",
              "words" : [

              ]
            }
          ]
        }

        """)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for transcript in [Self.solo, Self.duo, Self.untimed] {
            let exported = Exporter.export(transcript, format: .json)
            #expect(try decoder.decode(Transcript.self, from: Data(exported.utf8)) == transcript)
        }
    }

    @Test func cuesRespectEveryLimitAndNeverSpanUtterances() {
        let options = ExportOptions()
        for transcript in [Self.solo, Self.duo] {
            let cues = Exporter.cues(transcript, options: options)
            for cue in cues {
                #expect(cue.lines.count <= options.maxLinesPerCue)
                #expect(cue.lines.allSatisfy { $0.count <= options.maxCharactersPerLine })
                #expect(cue.end - cue.start <= options.maxCueDuration)
                #expect(transcript.utterances.contains { $0.start <= cue.start && cue.end <= $0.end })
            }
            #expect(cues.flatMap(\.lines).joined(separator: " ") == transcript.utterances.map(\.text).joined(separator: " "))
        }
    }

    @Test func timestampFormats() {
        #expect(Exporter.timestamp(1.234, separator: ",") == "00:00:01,234")
        #expect(Exporter.timestamp(1.234, separator: ".") == "00:00:01.234")
        #expect(Exporter.timestamp(3_725.4005, separator: ",") == "01:02:05,401")
        #expect(Exporter.timestamp(59.9996, separator: ".") == "00:01:00.000")
        #expect(Exporter.clock(36_000) == "10:00:00")
    }
}
