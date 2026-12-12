# Pausing a Live Session cuts paused time out of its tracks

Pausing a **Live Session** stops both sources (the **Source App** tap and the microphone) and keeps the track files open. Resuming restarts the sources and appends to the same files. Paused time is therefore absent from the tracks, not stored as silence. **Finalize** reads the stored tracks, so its word timestamps are positions in them, and playback of their mix (`Mix.caf`) lines up with the **Transcript** with no mapping. A Transcript's timeline is recorded time: an hour-long meeting paused for ten minutes plays back in fifty. At each pause the shorter track is padded with silence to the end of the longer, so both tracks restart together and any start-up offset between the two sources can't build up across pauses. That start-up offset is removed too: each time the sources start, each track gets silence in front of its first samples for the time they took to arrive, so a moment sits at the same position in both tracks. A Source App tap has delivered its first samples 1.4 s after the microphone, which put every **Echo** outside the `EchoFilter`'s 0.75 s window.

## Considered Options

- **Keep paused time as silence**: timestamps would match the wall clock, but the tracks, their playback, and diarization would carry dead air the user asked not to record.
- **Keep capturing and drop samples while paused**: both tracks would stay aligned without padding, but the microphone stays open (and its indicator on) while the user believes nothing is captured.
- **Cut the timeline but keep a list of pause points**: would let a Transcript show wall-clock times, at the cost of a mapping every consumer (playback, Export, the Draft Transcript) must apply. Nothing needs wall-clock times yet.

## Consequences

Resuming can fail, for example when the Source App quit while paused; the session then stops and Finalizes what it recorded. A **Draft Transcript** (#17) cuts **Utterances** on the same timeline, so an Utterance can't span a pause. A recovered session (#20) needs no record of its pauses, because its tracks already hold only recorded time.
