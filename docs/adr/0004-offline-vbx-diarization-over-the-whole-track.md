# Finalize diarizes each whole track with FluidAudio's offline VBx pipeline

**Finalize** finds **Speakers** with FluidAudio's offline pipeline (pyannote segmentation, WeSpeaker embeddings, VBx clustering) run once over each whole track, not per transcription chunk, so a voice keeps one key from start to end. Each word goes to the diarization turn it overlaps most (ties to the earlier turn; words between turns to the nearest one), an **Utterance** also ends where the Speaker changes, and Speakers are numbered by first appearance. The pipeline returns one voice embedding per Speaker, which the **Transcript** keeps for recognizing people across Transcripts later. Diarization runs on the Neural Engine alongside transcription on the GPU. The models come from the Hugging Face revision the pinned FluidAudio release names, so bumping FluidAudio is a deliberate step, like bumping cohere-metal (ADR 0001).

The user can say how many Speakers there are. Escriba then clusters the same embeddings again with a higher Fa until it hears that many voices, each with at least 5 s of speech, and merges the extra ones with Ward's method. On the 16 meetings of AMI's test set, the share of speech given to the wrong Speaker went from 2.6% to 1.8%. Starting from an Fa so low that 14 of the 16 had too few voices, it went from 22.7% to 1.9%.

## Considered Options

- **FluidAudio's own `numSpeakers`**: it clusters again with K-means, which prefers voices of equal length. On the same meetings the share was 3.0%, with one meeting at 22%, and it cut the main speaker of a 46-minute call into pieces that were the same person.
- **Sortformer**: very stable identities, but at most 4 Speakers and it misses quiet speech.
- **LS-EEND**: handles overlap well, up to 10 Speakers, but more false alarms and less stable identities.
- **`DiarizerManager`** (FluidAudio's legacy online diarizer): no Speaker cap, but the weakest on noise and similar voices, and the heaviest of the online diarizers.
- **Diarizing per chunk**: fits the transcription loop, but Speaker keys would restart every 30 s and need matching across chunks.

## Consequences

A Live Session's microphone track will become **Me** without diarization (#16); each track's voices are already kept apart, so only the Source App track needs the diarizer.

FluidAudio embeds a segmentation window every 2 s where pyannote's recipe embeds one every 1 s, so Escriba doubles VBx's Fa (0.07 to 0.14) to give each embedding the evidence the recipe's priors expect. At 0.07 a voice with one 5 s turn in a 30 s recording was merged into the other voice. At 0.16 and above, two long recordings gained an extra Speaker, so raise it further only against the Golden suite.
