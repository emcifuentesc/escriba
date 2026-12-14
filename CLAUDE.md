# Escriba

## Agent skills

### Issue tracker

Issues and PRDs live in GitHub Issues for `emcifuentesc/escriba`, managed with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Default vocabulary: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: `CONTEXT.md` + `docs/adr/` at the repo root. See `docs/agents/domain.md`.

## Running the app during verification

These rules exist because a test run once typed into another app on the maintainer's Mac.

- Never send synthetic keystrokes, clicks, or UI scripting (System Events, `CGEvent` posts, `osascript`) system-wide. Drive Escriba through in-process test hooks or launch arguments. If you must script the UI, first verify that the target is the Escriba process you launched and that it's frontmost at that instant.
- Never screenshot the whole desktop. Capture only Escriba's window.
- Never open the maintainer's real Library. Use the `-LibraryStorePath` launch argument or an isolated `HOME`. `-LibraryStorePath` also keeps the global Dictation and language shortcuts off, because a test build can inherit the maintainer's Accessibility grant.
- Tests must not paste into the frontmost app. Use the fake `TextInserter`.
- Keep audio playback short and quiet. Prefer tapping an `afplay` process.
