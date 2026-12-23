# The 2.15B model is an optional download next to Nano

ADR 0001 ruled out Cohere Transcribe 2.0 (2.15B) because it had no word timestamps and took about 4 GB of GPU memory. cohere-metal has since added its timestamps and an 8-bit bundle. Settings now offers it as **High Accuracy**, a 2.2 GB download. **Nano** stays the default, as **Standard**. Each model has its own manifest, and both are pinned to one cohere-metal commit.

Cohere reports fewer word errors for the larger model: 4.97% against 5.77% on the Open ASR Leaderboard's English sets, 2.99% against 4.51% on FLEURS's 14 languages, and 7.05% against 14.91% when languages are mixed. On an M3 Pro it transcribes 5.4 s of speech in 97 ms against 28 ms, and uses 2.2 GB of GPU memory against 0.5 GB.

Choosing a model downloads and loads it before it replaces the one in use, and only then is the choice saved. A download that fails or is cancelled leaves Escriba working as before, and choosing the model again resumes it. For a moment both models are in memory.

## Considered Options

- **Replace Nano**: one model to maintain, but every user would pay for the larger download and memory, and clear dictation gains little.
- **Save the choice first, then download**: a launch during the download would have no model to transcribe with.
- **The 200 MB and 132 MB Nano bundles**: smaller, but without word timestamps, which Speakers and playback need.

## Consequences

Dictation's 150 ms target holds for Nano only. With the larger model it can take 150 to 160 ms while a file is being transcribed, so the golden suite allows it 200 ms. Diarization is a separate set of models, so the larger model doesn't tell Speakers apart any better.
