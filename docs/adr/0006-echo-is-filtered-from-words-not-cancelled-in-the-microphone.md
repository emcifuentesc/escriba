# Echo is filtered from Me's words, not cancelled in the microphone

On the Mac's speakers the microphone hears the **Source App**, and that **Echo** must never be attributed to **Me**. A **Live Session** records the plain microphone, and an `EchoFilter` takes the Echo out of Me's words afterwards. A microphone word is an echo when the Source App track has the same word (ignoring case, accents and punctuation) within 0.75 s. A run of two or more such words is dropped from Me, and so is a one-word **Utterance** that is entirely echo. The rest of the Utterance stays, split around the run, so Me talking over the Source App is kept. **Finalize** applies the filter to the whole track, and the **Draft Transcript** reapplies it to Me's Utterances each time an Utterance from either track arrives, so the order in which the two tracks' Utterances are transcribed doesn't matter. When a Live Session starts on the built-in speakers, Escriba suggests headphones without stopping anything.

## Considered Options

- **Apple's voice processing on the microphone** (`setVoiceProcessingEnabled`): the usual echo canceller for calls. Measured with the Source App tap running (`Golden.LiveSessionCapture.voiceProcessingAndTheSourceAppTap`), it took 1.1 to 1.3 s to start instead of 0.2 s, blocking the main actor, and it ducked the Source App's sound by about 10 dB or more in the Source App's own track, even with advanced ducking off and the minimum ducking level. That makes the Source App track worse to transcribe, and makes the meeting quieter for the user. `MicrophoneStream(voiceProcessing:)` remains for re-measuring.
- **Cross-correlating the two tracks' audio**: finds the echo's delay well, but deciding which microphone audio to drop still needs the words, and a correlation threshold that holds at every speaker volume and room is harder to tune than matching words.
- **Dropping a whole microphone Utterance whose text resembles the Source App's**: simpler, but Finalize groups Me's words at 0.8 s pauses, so an Utterance often holds Echo and Me's own reply together, and either the Echo stays or Me's reply goes.

## Consequences

Me saying two of the Source App's words in a row at the same moment, such as repeating a phrase back, loses those words. A word the two tracks transcribe differently inside an echo run is dropped with the run; at the edge of a run it stays on Me. The filter needs both tracks transcribed in the same language, which a **Transcript** guarantees.
