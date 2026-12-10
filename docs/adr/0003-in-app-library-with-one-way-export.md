# Transcripts live in an in-app Library; Obsidian gets one-way Export

Transcripts are stored in an internal **Library** (SwiftData under Application Support), not as plain Markdown/JSON folders on disk, even though the user is an Obsidian user and the app is open source. The Library is the single source of truth for corrections (**Merge Speakers**, **Reassign**, text edits, **Speaker Labels**). Obsidian gets an on-demand, one-way **Export** to a configured **Vault Target** that asks before overwriting an existing note, so edits made in Obsidian are never silently overwritten, and edits in Obsidian never flow back.

## Considered Options

- **Plain folders as source of truth** (`transcript.json` + generated `transcript.md` + audio): greppable, syncs anywhere, outlives the app. Rejected in favor of an in-app library with explicit export.
- **Automatic sync to the vault on every change**: convenient, but if the user edits a note in Obsidian and then renames a Speaker in Escriba, the next sync overwrites their Obsidian edits.

## Consequences

**File Transcriptions** store only a bookmark to the **Original File** (never a copy). If that file is deleted, the text survives but playback and re-Finalize don't.
