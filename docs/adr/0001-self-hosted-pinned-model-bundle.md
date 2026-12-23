# Ship the model as a self-hosted, pinned cohere-metal bundle

cohere-metal can't load Cohere's Hugging Face checkpoint directly; it needs a bundle produced by its Python `tools/export.py`, and word timestamps only work with bundles from a recent export. Escriba downloads a pre-exported **Nano q8/q4** bundle (485 MB, keeps word timestamps) on first launch from a public Hugging Face repo we control, at a pinned revision with a SHA-256 check. The bundle is exported by the same cohere-metal commit the app pins. Cohere's weights are Apache 2.0 and not gated, so redistribution is allowed with the license, attribution, and a note that the files were converted.

## Considered Options

- **Cohere's checkpoint directly**: not readable by the engine.
- **Run `export.py` inside the app**: requires shipping or finding Python with torch, a fragile download of about 2 GB.
- **Community bundles already on Hugging Face** (e.g. `*/cohere-transcribe-2.0-nano-metal-q8q4`): free, but they can vanish or change, their export version is unknown (timestamps may silently fail), and their provenance is unverified. An acceptable fallback if pinned to a commit hash.
- **The 2.15B model**: more accurate, but at the time it had no word timestamps and took about 4 GB of GPU memory, which breaks diarization alignment and word-level playback. ADR 0008 offers it as an option now that both are solved.

## Consequences

Bumping cohere-metal is a deliberate release step: re-export each model and, if its weights changed, upload it and update its pinned revision and hashes. Settings offers a custom model folder as an escape hatch.
