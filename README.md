# Escriba

**Private, on-device transcription for your Mac.** Escriba transcribes recordings and live meetings with speaker labels, and dictates into any app, using Cohere Transcribe on Apple Silicon. Your audio never leaves your Mac.

<img src="docs/images/escriba.png" alt="Escriba's Library window showing a meeting Transcript with two labeled Speakers, Ana and Daniel, and a playback bar" width="900">

- **Transcribe files.** Drop in a meeting recording, voice memo or video (mp4, mov, m4a, mp3, wav, and more) and get a Transcript with timestamps and Speakers.
- **Transcribe meetings live.** Record one app's audio, such as Zoom, Meet in your browser, or Teams, plus your microphone. A Draft Transcript fills in as people talk, and when you stop, Escriba tells the voices apart.
- **Label Speakers.** Name each Speaker, merge or reassign, and edit text. Click the text to play the audio from that moment.
- **Dictate anywhere.** Hold a key, speak, let go, and the text is typed where your cursor is, in any app. Switch languages with a shortcut.
- **Search and export.** Search every Transcript in your Library. Export to Markdown, plain text, SRT or VTT subtitles, or JSON, or send it straight to Obsidian.
- **Private and offline.** Transcription and speaker identification run on your Mac's GPU and Neural Engine. After the one-time model download, nothing goes over the network except update checks.

Escriba is free and open source under the MIT License.

## Install

Escriba needs macOS 26 or later and Apple Silicon. It's tested on M3 and later. On earlier chips it hasn't been validated yet, so it may be slower or not fully work; Escriba tells you once and lets you continue.

With [Homebrew](https://brew.sh):

```sh
brew tap emcifuentesc/escriba
brew trust emcifuentesc/escriba
brew install --cask escriba
```

Homebrew asks you to trust a third-party tap once before it installs from it.

Or download the .dmg from the [latest release](https://github.com/emcifuentesc/escriba/releases/latest), open it, and drag Escriba to Applications. The app is signed and notarized by Apple.

Escriba updates itself. It checks for a new version once a day, and you can check from Settings → Updates.

On first launch Escriba asks for Microphone, System Audio Recording and Accessibility access, and downloads the speech model (about 485 MB). Each feature needs only some of these: File Transcription needs none, Live Sessions need Microphone and System Audio Recording, and Dictation needs Microphone and Accessibility.

## Transcribe a file

Choose Transcribe File… from the menu bar, or drop files on the Library window. If you know how many people speak, you can say so there. Files queue up and are transcribed one after another; the Library shows progress. Open a Transcript to read it, play it back from any point, correct Speakers, and export it.

## Live Session

Choose Start Live Session… from the menu, pick the Source App (apps playing sound are listed first) and the language, and start. Escriba records only that app's sound, plus your microphone, each to its own file in the Library as it goes. A browser is captured as a whole, every tab included. The language is pre-filled from the Active Language and stays fixed for the session. If you know how many other people will speak, you can say so. While recording, the menu bar icon turns into a record symbol with the elapsed time. Stop Live Session in the menu Finalizes the recording: your microphone is always Me, and the Source App's voices are diarized into Speakers. A Live Session needs Microphone and System Audio Recording access. When the input device changes mid-session, say headphones connect or switch profiles, recording carries on from the new default input. If the microphone still sends no audio for 2 seconds, a warning appears above the Dock and in the menu, and the session goes on with the Source App. A session whose microphone recorded nothing Finalizes with the Source App's Speakers alone.

## Correcting Speakers

In a Finalized Transcript, click a Speaker's name to give it a Speaker Label, or open Speakers in the toolbar to label them all and Merge Speakers that diarization split. Right-click an Utterance to Reassign it to another Speaker or to edit its text; an edited Utterance plays from its start, since its word timings no longer match. Corrections are kept in the Library, appear in every Export, and can be undone with ⌘Z. Me can be labeled but never merged with the Source App's Speakers.

If diarization took two people for one, choose the Number of Speakers in the Transcript's Re-Finalize menu.

Re-Finalize, in the same or another language or with another Number of Speakers, queues a new pass over the audio. When it finishes, labels follow each voice to its new Speaker, and merges, reassignments and text edits follow their time range. If anything can't be carried over (an edit, after a change of language, or a voice that no longer matches), Escriba lists it and asks before replacing the Transcript.

## Dictation

Hold Right Command, speak, and let go: the text is pasted at the cursor of the app you're in, and your clipboard is put back afterwards. To dictate without holding the key, double-tap it, speak, and tap it once more to finish. Dictation needs Microphone and Accessibility access and a loaded model.

To change the shortcut, click it in Settings and press the new one. It can be a modifier key on its own, like Right ⌘, Left ⌃ or fn, or a key held with ⌘, ⌃ or ⌥, like ⌃⌥Space. A key with a modifier is never typed into the app you're dictating into. Escape cancels, and the clear button goes back to Right Command.

While Dictation listens, the menu bar icon becomes a microphone, and while it turns a long Dictation into text, an ellipsis. With Play sounds on in Settings, the default, a quiet tink marks the start, a pop the end, and a low tone a failure. The start sound plays as the microphone opens and is never transcribed.

Dictation transcribes in the Active Language, shown next to the menu bar icon. In Settings, turn on the languages you dictate in (the Language Set), optionally with Auto to let the model detect the language. Press Control-Option-L to cycle through them, or record another shortcut in Settings; a brief toast names the new one. You can also pick one from the menu. The Active Language never affects Live Sessions or File Transcriptions.

The menu's Recent Dictations lists the last 20 Dictations since launch; choose one to copy it.

## Shortcuts

Escriba's actions appear in the Shortcuts app, in Spotlight and to Siri. They go through the same Library, Queue and Live Session as the menus.

- **Transcribe File** queues a file and returns its Transcript once it's done. Turn off Wait Until Done to return right away.
- **Start Live Session** captures the Source App you pick. Leave it empty and Escriba captures the one app playing sound, or asks which app when several are.
- **Stop Live Session** stops the recording; Escriba then Finalizes it.
- **Get Latest Transcript** returns the newest Finalized Transcript, with its title and text. A Live Session still recording or Finalizing is skipped.
- **Export Transcript** returns a Transcript as a Markdown, plain text, SRT, VTT or JSON file.

A Transcript passed to an action that wants text becomes its text. The actions fail with a message when the model isn't available or a Live Session is missing a permission.

## Model

On first launch Escriba downloads the model bundle (about 485 MB) from a pinned Hugging Face revision ([snakebird/cohere-transcribe-2.0-nano-metal-q8q4](https://huggingface.co/snakebird/cohere-transcribe-2.0-nano-metal-q8q4)) into `~/Library/Application Support/Escriba/models/`, and checks every file's SHA-256. An interrupted download resumes on the next launch. Settings can point Escriba at a different bundle folder instead.

Settings also offers **High Accuracy**, Cohere Transcribe 2.0 with 2.15 billion parameters ([snakebird/cohere-transcribe-2.0-metal-q8q4](https://huggingface.co/snakebird/cohere-transcribe-2.0-metal-q8q4), about 2.2 GB). It makes fewer mistakes, most of all in meetings and when languages are mixed. It takes about three times as long as the standard model and uses about 2 GB of GPU memory. The current model keeps working while the other one downloads, and either can be deleted while it isn't in use. Both use the same models to tell Speakers apart.

Telling Speakers apart uses [FluidAudio](https://github.com/FluidInference/FluidAudio)'s offline diarization models (about 22 MB), downloaded the first time they're needed.

## Contributing

Building from source, the test suites and trial runs are described in [CONTRIBUTING.md](CONTRIBUTING.md). Bugs and ideas go in [Issues](https://github.com/emcifuentesc/escriba/issues).

## Attribution

Escriba transcribes with **Cohere Transcribe 2.0 Nano**, or **Cohere Transcribe 2.0** if you choose High Accuracy, by [Cohere Labs](https://cohere.com/research), licensed under the Apache License 2.0. The model weights are Cohere's and are not covered by Escriba's MIT license. The bundles Escriba downloads were converted from Cohere's checkpoints for use with cohere-metal.

The transcription engine is [cohere-metal](https://github.com/BradleyFarquharson/cohere-metal) by Bradley Farquharson, licensed under the MIT License.

Diarization runs on [FluidAudio](https://github.com/FluidInference/FluidAudio) by Fluid Inference, licensed under the Apache License 2.0. Its diarization models are Fluid Inference's modified Core ML conversions of [pyannote speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) (pyannote, WeSpeaker) with PLDA parameters from BUT Speech@FIT, licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

## License

Escriba's source code is released under the [MIT License](LICENSE).
