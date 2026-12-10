# Live Sessions transcribe per Utterance, then Finalize the whole recording

cohere-metal has no streaming; it only transcribes whole clips. Live Sessions therefore cut each track (mic and **Source App**) into **Utterances** with VAD and transcribe each one when it ends (about 1 s behind the speaker), building a **Draft Transcript** with temporary **Speakers**. When the session stops, **Finalize** reruns diarization over the full audio and adds word timestamps. This is the same pass every **File Transcription** goes through, so both modes end in the same state. A side effect: **Speaker Labels** can only be assigned after Finalize, because temporary Speakers may be renumbered.

## Considered Options

- **Record now, transcribe at stop**: simplest and most accurate, but no text during the meeting.
- **Live captions by re-running on the growing clip** (the cohere-metal README's suggestion): words appear mid-sentence, but the GPU stays busy for the whole meeting, earlier text keeps changing, and it competes with **Dictation** for the GPU.
