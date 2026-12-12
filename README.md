# Escriba

Escriba is an open-source macOS menu bar app that turns speech into text on your Mac, with nothing sent to the cloud. It transcribes recordings, transcribes meetings live, and dictates into any text field.

It requires macOS 26 and Apple Silicon. M3 and later are officially supported. On older chips Escriba warns you and offers a "Try Anyway" option.

Escriba is in early development. The current build is the app skeleton: a menu bar item, an empty Library window, the chip check, a first-launch setup that asks for Microphone, System Audio Recording, and Accessibility access, and the model download.

## Install

With [Homebrew](https://brew.sh):

```sh
brew tap emcifuentesc/escriba
brew trust emcifuentesc/escriba
brew install --cask escriba
```

Homebrew asks you to trust a third-party tap once before it installs from it.

Or download the .dmg from the [latest release](https://github.com/emcifuentesc/escriba/releases/latest), open it, and drag Escriba to Applications. The app is signed and notarized.

Escriba updates itself: it checks for a new version once a day, and you can check from "Check for Updates…" in the menu. RELEASING.md describes how releases are made.

## Model

On first launch Escriba downloads the model bundle (about 485 MB) from a pinned Hugging Face revision into `~/Library/Application Support/Escriba/models/` and checks every file's SHA-256. An interrupted download resumes on the next launch. The pinned revision and checksums live in `App/Resources/model-manifest.json`.

The bundle is not published yet, so for now Escriba asks for a custom model folder in Settings. Point it at a bundle exported with cohere-metal's `tools/export.py` at the commit in the manifest.

Telling Speakers apart uses [FluidAudio](https://github.com/FluidInference/FluidAudio)'s offline diarization models (about 22 MB). Escriba downloads them the first time it transcribes a file, into `~/Library/Application Support/Escriba/models/diarization/`, from the Hugging Face revision that the pinned FluidAudio release names.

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

### Golden-audio tests

The golden-audio suite runs the real engines, cohere-metal and FluidAudio, over recordings whose words and Speakers are known. It needs a model bundle and a Metal 4 GPU. Without either it is skipped and says why, which is what happens in CI. Give it a bundle with `ESCRIBA_MODEL_FOLDER`, or let it find the one the app downloaded:

```sh
cd Packages/EscribaCore
ESCRIBA_MODEL_FOLDER=/path/to/bundle swift test --filter Golden
```

It takes a few minutes. The first run downloads the diarization models into the app's folder. It checks that:

- every fixture is transcribed as a File Transcription within its word error rate, with one Speaker per voice and every Utterance on the right Speaker. The English conversation is longer than 30 s, so a word lost or repeated where two chunks meet counts against it.
- the dictation fixture is inserted within 150 ms of releasing the hotkey, five times, after an idle long enough for the GPU to clock down. It is also inserted within 150 ms while a long File Transcription is running, because the Queue yields to Dictation. The same run without yielding prints how long Dictation waits behind the chunk in flight.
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

## Live Session

Choose Start Live Session… from the menu, pick the Source App (apps playing sound are listed first) and the language, and start. Escriba records only that app's sound, plus your microphone, each to its own file in the Library as it goes. A browser is captured as a whole, every tab included. The language is pre-filled from the Active Language and stays fixed for the session. While recording, the menu bar icon turns into a record symbol with the elapsed time. Stop Live Session in the menu Finalizes the recording: your microphone is always Me, and the Source App's voices are diarized into Speakers. A Live Session needs Microphone and System Audio Recording access. When the input device changes mid-session, say headphones connect or switch profiles, recording carries on from the new default input. If the microphone still sends no audio for 2 seconds, a warning appears above the Dock and in the menu, and the session goes on with the Source App. A session whose microphone recorded nothing Finalizes with the Source App's Speakers alone.

A trial run can start and stop one without clicking: `open -n Escriba.app --args -LibraryStorePath /tmp/escriba-trial/Library.store -StartLiveSession <Source App pid or bundle ID> -StopLiveSessionAfter 60`. Launch it with `open`, not the binary, so macOS checks Escriba's own permissions rather than the terminal's.

## Correcting Speakers

In a Finalized Transcript, click a Speaker's name to give it a Speaker Label, or open Speakers in the toolbar to label them all and Merge Speakers that diarization split. Right-click an Utterance to Reassign it to another Speaker or to edit its text; an edited Utterance plays from its start, since its word timings no longer match. Corrections are kept in the Library, appear in every Export, and can be undone with ⌘Z. Me can be labeled but never merged with the Source App's Speakers.

Re-Finalize, in the same or another language, queues a new pass over the audio. When it finishes, labels follow each voice to its new Speaker, and merges, reassignments and text edits follow their time range. If anything can't be carried over (an edit, after a change of language, or a voice that no longer matches), Escriba lists it and asks before replacing the Transcript.

To try the app without touching your Library, launch it with another store: `open -n Escriba.app --args -LibraryStorePath /tmp/escriba-trial/Library.store`.

## Dictation

Hold Right Option, speak, and let go: the text is pasted at the cursor of the app you're in, and your clipboard is put back afterwards. To dictate without holding the key, double-tap it, speak, and tap it once more to finish. Change the key in Settings. Dictation needs Microphone and Accessibility access and a loaded model.

Dictation transcribes in the Active Language, shown next to the menu bar icon. In Settings, turn on the languages you dictate in (the Language Set), optionally with Auto to let the model detect the language. Press Control-Option-L to cycle through them; a brief toast names the new one. You can also pick one from the menu. The Active Language never affects Live Sessions or File Transcriptions.

The menu's Recent Dictations lists the last 20 Dictations since launch; choose one to copy it.

## Attribution

Escriba transcribes with **Cohere Transcribe 2.0 Nano** by [Cohere Labs](https://cohere.com/research), licensed under the Apache License 2.0. The model weights are Cohere's and are not covered by Escriba's MIT license. The bundle Escriba downloads was converted from Cohere's checkpoint for use with cohere-metal.

The transcription engine is [cohere-metal](https://github.com/BradleyFarquharson/cohere-metal) by Bradley Farquharson, licensed under the MIT License.

Diarization runs on [FluidAudio](https://github.com/FluidInference/FluidAudio) by Fluid Inference, licensed under the Apache License 2.0. Its diarization models are Fluid Inference's modified Core ML conversions of [pyannote speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) (pyannote, WeSpeaker) with PLDA parameters from BUT Speech@FIT, licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

## License

Escriba's source code is released under the [MIT License](LICENSE).
