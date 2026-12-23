# Contributing to Escriba

## Build

You need Xcode 27 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The Xcode project is generated from `project.yml` and is not checked in. Xcode 26 builds the app only with `MACOSX_DEPLOYMENT_TARGET=26.0`, and it compiles cohere-metal's Metal kernels into a library instead of copying the sources the engine compiles at runtime, so the model fails to load.

```sh
brew install xcodegen
xcodegen
open Escriba.xcodeproj
```

To build from the command line:

```sh
xcodebuild -scheme Escriba -destination 'platform=macOS' build
```

The app is signed ad hoc ("Sign to Run Locally"), so no Apple developer account is needed. Released builds are signed with Developer ID by the release workflow (RELEASING.md).

All logic lives in the `EscribaCore` Swift package. Run its tests with:

```sh
cd Packages/EscribaCore
swift test
```

## Golden-audio tests

The golden-audio suite runs the real engines, cohere-metal and FluidAudio, over recordings whose words and Speakers are known. It needs a model bundle and a Metal 4 GPU. Without either it is skipped and says why, which is what happens in CI. Give it a bundle with `ESCRIBA_MODEL_FOLDER`, or let it find the one the app downloaded:

```sh
cd Packages/EscribaCore
ESCRIBA_MODEL_FOLDER=/path/to/bundle swift test --filter Golden
```

It takes a few minutes. The first run downloads the diarization models into the app's folder. It checks that:

- every fixture is transcribed as a File Transcription within its word error rate, with one Speaker per voice and every Utterance on the right Speaker. The English conversation is longer than 30 s, so a word lost or repeated where two chunks meet counts against it.
- the dictation fixture is inserted within 150 ms of releasing the hotkey (200 ms with the High Accuracy model), five times, after an idle long enough for the GPU to clock down. It is also inserted within that time while a long File Transcription is running, because the Queue yields to Dictation. The same run without yielding prints how long Dictation waits behind the chunk in flight.
- during a Live Session, each Draft Utterance arrives within 1 s of the speaker pausing. The dictation fixture is fed three times, with silence after each, at real-time pace through the real Silero VAD and transcriber. The first run downloads the Silero model.
- Spanish dictated with the Active Language set to Spanish and to Auto comes out as the Spanish spoken.
- an hour of audio is Finalized with diarization within 90 s, measured on the English conversation repeated to about five minutes. The target is for an M3 Pro.
- subtitle cues line up with the real word timestamps. The exports are written to a temporary folder for external tools to parse.
- cancelling a queued File Transcription part way through leaves no Transcript, and the files after it land in order.
- in the Echo case, the microphone hears Me and the Source App coming back out of the speakers. The Source App's words go to its Speakers and Me holds only Me's words.

The word error rate ignores case and punctuation and counts accents: "sí" for "si" is an error.

The fixtures in `Packages/EscribaCore/Tests/GoldenAudio` are synthetic: macOS system voices reading scripts, no real people. A two-person English conversation, a two-person Spanish one, a short Dictation, and the Echo case. `generate.swift` there holds the scripts and makes every file:

```sh
swift Packages/EscribaCore/Tests/GoldenAudio/generate.swift
```

To add a fixture, add its script to `generate.swift` and run it. It writes the audio, the text spoken in it (`<name>.txt`), and what to expect of it (`<name>.json`): the language, the highest word error rate allowed, how many Speakers, and when each voice starts a turn. The suite picks up every audio file in the folder that has a `.txt` beside it.

Real recordings go in `Packages/EscribaCore/Tests/GoldenAudio/private/`, only with the consent of everyone in them. The folder is gitignored, and the suite runs whatever is in it the same way, each with its `.txt` and an optional `.json`. Its README describes the format.

Tests that record from the real microphone or System Audio play sound and need Microphone and System Audio Recording access for the terminal, so they also need `ESCRIBA_CAPTURE_TESTS=1`. The Live Session tests play fixtures with `afplay` and tap them as the Source App. One has `say` speak in another process meanwhile and checks that the Source App track holds the fixture's words and none of `say`'s, then Finalizes both tracks with the microphone as Me. One pauses part way and checks that what played while paused is in neither the tracks nor the Transcript. One plays the English conversation quietly with the Draft Transcript on, prints each Draft Utterance and its latency as it arrives, then the Finalized Transcript. One plays silence and checks the silence warning and auto-stop:

```sh
ESCRIBA_CAPTURE_TESTS=1 ESCRIBA_MODEL_FOLDER=/path/to/bundle swift test --filter "Golden|MicrophoneCapture"
```

## Trial runs

To try the app without touching your Library, launch it with another store: `open -n Escriba.app --args -LibraryStorePath /tmp/escriba-trial/Library.store`.

A trial run can start and stop a Live Session without clicking: `open -n Escriba.app --args -LibraryStorePath /tmp/escriba-trial/Library.store -StartLiveSession <Source App pid or bundle ID> -StopLiveSessionAfter 60`. Launch it with `open`, not the binary, so macOS checks Escriba's own permissions rather than the terminal's.

A trial run never saves the model it uses, so your own choice stays. `-UseModel <nano|large>` switches model at launch, and `-ModelsDirectory <folder>` keeps its downloads out of your models folder.

## Releasing

RELEASING.md describes how releases are made.
