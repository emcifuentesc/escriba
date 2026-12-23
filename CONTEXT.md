# Escriba

A personal, open-source macOS app (macOS 26, Apple Silicon) that turns speech into text locally using Cohere Transcribe. It has three modes: transcribing existing recordings, transcribing meetings live, and dictating into any text field.

## Language

### Modes

**File Transcription**:
Turning an existing audio or video file (mp4, mov, wav, mp3, …) into a **Transcript**.
_Avoid_: Import, upload

**Live Session**:
Capturing system audio and microphone during a meeting while it happens, and producing a **Transcript** from them.
_Avoid_: Live recording, listening mode

**Dictation**:
Speech captured after a global shortcut is pressed, transcribed, and inserted as text at the cursor in whatever app has focus.
_Avoid_: Text-to-speech, TTS (that is the opposite direction and out of scope)

**Dictation Shortcut**:
What the user holds, or double-taps, to dictate: a modifier key on its own (Right ⌘, fn) or a key held with ⌘, ⌃ or ⌥ (⌃⌥Space). Recorded in Settings. A combination's keystrokes never reach the app being dictated into.

**Vocabulary**:
The user's **Replacements** and **Spoken Commands**. They change a **Dictation**'s text after transcription and before it's inserted.

**Replacement**:
A spoken word or phrase and how to write it ("escriba" → "Escriba"). It matches whole words, in any case.
_Avoid_: Custom word, dictionary entry

**Spoken Command**:
A word said during **Dictation** that writes punctuation or a line break instead ("comma", "new line", "punto"). Each language has its own words; with **Auto**, every language's words apply. They're off until the user turns them on, since the model already punctuates.

**Source App**:
The single app (Zoom, a browser, Teams…) whose audio a **Live Session** captures as the system track. Other apps' sound is ignored.
_Avoid_: Target, tapped process

**Echo**:
Audio from the **Source App** that the microphone picks up from the speakers or headphones. It must never be attributed to **Me**.

### Language

**Language Set**:
The languages the user has enabled, chosen from the model's 14, optionally including **Auto**.
_Avoid_: Supported languages (that means all 14)

**Active Language**:
The single member of the **Language Set** currently used for transcription. It is shown in the menu bar and switched by a hotkey that cycles through the **Language Set**, with a brief toast naming the new choice.

**Auto**:
Letting the model detect the spoken language itself instead of being told one.

### Output

**Transcript**:
The time-stamped text produced from a **File Transcription** or a **Live Session**.
_Avoid_: Notes, minutes

**Utterance**:
A continuous stretch of speech from one track, bounded by pauses. It is the unit of text in a **Transcript**.
_Avoid_: Segment, chunk, line

**Draft Transcript**:
A **Transcript** still being built during a **Live Session**: **Utterances** arrive in near real time with temporary **Speakers**.

**Finalize**:
The pass that turns a recording into a final **Transcript**: diarization over the full audio, stable **Speakers**, and word timestamps. Every **File Transcription** goes through it, and so does every **Live Session** when it stops.
_Avoid_: Post-process, reprocess

**Speaker**:
One distinct voice detected within a single **Transcript**, at first named generically ("Speaker 2").
_Avoid_: Participant, attendee, voice

**Speaker Label**:
The human name the user gives a **Speaker** ("Ana"). It applies only within that **Transcript**.
_Avoid_: Tag, alias

**Merge Speakers**:
A user correction that combines two **Speakers** diarization wrongly split into one, keeping one **Speaker Label**.

**Reassign**:
A user correction that moves one **Utterance** to a different **Speaker**.

**Summary**:
What a **Transcript** says, written on the Mac by Apple's on-device language model: a short overview, key points, and action items. An action item has an owner only when it is a **Speaker Label** or **Me**.
_Avoid_: Minutes, recap, notes

**Known Voice**:
A person the user has labeled, recognized by the voices of the **Speakers** carrying their **Speaker Label** across the **Library**. Escriba suggests that label for a new **Speaker** who sounds like them; the user accepts, changes or rejects the suggestion. Forgetting a Known Voice keeps the labels already given.
_Avoid_: Voice profile, enrollment

**Me**:
The **Speaker** for the microphone track of a **Live Session**. It is labeled automatically and never inferred by diarization.

**Library**:
The collection of all **Transcripts**, kept inside Escriba and browsed only in the app.
_Avoid_: Archive, folder, vault

**Export**:
Writing a **Transcript** out of the **Library** into a portable file format.

**Vault Target**:
The Obsidian vault and folder that "Send to Obsidian" **Exports** a **Transcript** into as a Markdown note.
_Avoid_: Sync folder

**Original File**:
The user's audio or video file behind a **File Transcription**. The **Library** references it and never copies it.
_Avoid_: Source file, upload

**Queue**:
The ordered list of pending **File Transcriptions** and **Finalize** passes. It runs one at a time and yields to **Live Sessions** and **Dictation**.
_Avoid_: Jobs, batch

## Relationships

- The **Active Language** governs **Dictation** only. **Live Sessions** and **File Transcriptions** choose their language when they start (pre-filled from the **Active Language** for Live Sessions, **Auto** for files)
- A **Transcript** has exactly one language. A running **Live Session** never changes language, even if the **Active Language** changes
- A **File Transcription** produces exactly one **Transcript**
- A **Live Session** produces exactly one **Transcript**
- **Dictation** produces inserted text, not a **Transcript**
- The **Vocabulary** applies to **Dictation** only. **Transcripts** keep the words the model wrote
- A **Transcript** has one or more **Speakers**. Each **Speaker** may have one **Speaker Label**
- A **Live Session** **Transcript** always includes **Me**. A **File Transcription** **Transcript** never does automatically
- The **Library** holds every **Transcript**; a **Live Session**'s audio lives in the **Library**, while a **File Transcription** only points to its **Original File**
- **Export** is one-way and on demand; the **Library** is the source of truth, and re-exporting to a **Vault Target** asks before overwriting an existing note
- With wikilinks enabled, each **Speaker Label** becomes an Obsidian link, so a person's note backlinks to every **Transcript** they spoke in
- A **Live Session** captures exactly one **Source App** plus the microphone
- A mic **Utterance** that duplicates a system **Utterance** is **Echo** and is dropped
- A **Live Session** is always started by the user, may be paused (paused time is not recorded), and stops by the user or after sustained silence on both tracks
- An interrupted **Live Session** (crash, power loss) is recoverable: its audio and **Draft Transcript** are on disk and can be **Finalized** on the next launch
- A **Live Session** produces a **Draft Transcript** until it stops, then is **Finalized**
- **Speaker Labels** can only be assigned after **Finalize**, because **Speakers** in a **Draft Transcript** are temporary
- After **Finalize**, the user may edit an **Utterance**'s text, **Reassign** it, or **Merge Speakers**. Re-running **Finalize** on an edited **Transcript** must not silently discard those corrections
- The user may say how many **Speakers** a **Transcript** has, not counting **Me**; otherwise diarization finds out
- **Speakers** are recognized across **Transcripts** only by suggestion: after **Finalize**, a **Speaker** who sounds like a **Known Voice** gets its **Speaker Label** as a suggestion. **Me** is never matched, and no two **Speakers** of one **Transcript** get the same suggestion

## Example dialogue

> **Dev:** "During a **Live Session**, can I rename Speaker 2 to Ana right away?"
> **Domain expert:** "No. That's still a **Draft Transcript**, so Speaker 2 is temporary. After you stop, **Finalize** settles the **Speakers**, and then you label them. If diarization split Ana in two, **Merge Speakers**."
> **Dev:** "And if Ana's voice leaks from the speakers into my mic?"
> **Domain expert:** "That's **Echo**. It's dropped, never attributed to **Me**."
> **Dev:** "If I switch the **Active Language** to EN mid-call?"
> **Domain expert:** "Only **Dictation** follows it. The running **Live Session** keeps the language it started with; a **Transcript** has one language."

## Flagged ambiguities

- "identify voices" could mean me-vs-them, speakers within one Transcript, or recognizing people across meetings. Resolved: all three; recognizing people across meetings suggests a **Speaker Label** from a **Known Voice** and never applies one silently.
- "text to speech" in the original brief meant speech-to-text **Dictation**. Resolved: TTS is out of scope.
