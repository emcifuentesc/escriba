# Escriba

Escriba is an open-source macOS menu bar app that turns speech into text on your Mac, with nothing sent to the cloud. It transcribes recordings, transcribes meetings live, and dictates into any text field.

It requires macOS 26 and Apple Silicon. M3 and later are officially supported. On older chips Escriba warns you and offers a "Try Anyway" option.

Escriba is in early development. The current build is the app skeleton: a menu bar item, an empty Library window, the chip check, a first-launch setup that asks for Microphone, System Audio Recording, and Accessibility access, and the model download.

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

The app is signed ad hoc ("Sign to Run Locally"), so no Apple developer account is needed.

All logic lives in the `EscribaCore` Swift package. Run its tests with:

```sh
cd Packages/EscribaCore
swift test
```

The engine tests are skipped unless you give them a model bundle and a clip. The Dictation latency test needs a clip of at least 5 s and checks that text is inserted within 150 ms of releasing the hotkey:

```sh
ESCRIBA_MODEL_FOLDER=/path/to/bundle ESCRIBA_TEST_CLIP=/path/to/clip.wav swift test --filter "CohereMetalTranscriberTests|DictationLatencyTests"
```

The Dictation language test checks that a Spanish clip dictated with the Active Language set to Spanish and to Auto comes out in Spanish:

```sh
ESCRIBA_MODEL_FOLDER=/path/to/bundle ESCRIBA_SPANISH_CLIP=/path/to/spanish.wav swift test --filter DictationLanguageTests
```

The diarization test needs a clip for each of two or more different voices, in one language. It downloads the diarization models on its first run, cuts each clip in two, takes turns with the halves, and checks that every Utterance goes to the right Speaker, one per voice. It also prints how long diarization and Finalize take, scaled to an hour of audio:

```sh
ESCRIBA_MODEL_FOLDER=/path/to/bundle ESCRIBA_SPEAKER_CLIPS=/path/to/a.wav:/path/to/b.wav swift test --filter FluidAudioDiarizerEngineTests
```

The Queue test queues files into a fresh Library, cancels the first while it is being Finalized, and checks that it leaves no Transcript and the others land in order. Make the first file longer than 30 s so it spans several chunks:

```sh
ESCRIBA_MODEL_FOLDER=/path/to/bundle ESCRIBA_QUEUE_FILES=/path/to/long.wav:/path/to/b.wav:/path/to/c.m4a swift test --filter QueueEngineTests
```

The microphone test records 2 s from the default input and needs microphone access for the terminal:

```sh
ESCRIBA_MIC_TEST=1 swift test --filter MicrophoneCaptureTests
```

The Live Session test plays an English clip with `afplay`, taps it as the Source App, and has `say` speak in another process meanwhile. It checks that the Source App track transcribes like the clip and holds none of `say`'s words, then Finalizes both tracks with the microphone as Me. It plays sound aloud and needs System Audio Recording and Microphone access for the terminal:

```sh
ESCRIBA_MODEL_FOLDER=/path/to/bundle ESCRIBA_LIVE_SESSION_CLIP=/path/to/clip.wav swift test --filter LiveSessionCaptureTests
```

## Live Session

Choose Start Live Session… from the menu, pick the Source App (apps playing sound are listed first) and the language, and start. Escriba records only that app's sound, plus your microphone, each to its own file in the Library as it goes. A browser is captured as a whole, every tab included. The language is pre-filled from the Active Language and stays fixed for the session. While recording, the menu bar icon turns into a record symbol with the elapsed time. Stop Live Session in the menu Finalizes the recording: your microphone is always Me, and the Source App's voices are diarized into Speakers. A Live Session needs Microphone and System Audio Recording access.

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
