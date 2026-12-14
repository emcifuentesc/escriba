# Summaries are written on the Mac, in parts when a Transcript is long

A **Summary** is written by Apple's on-device language model (FoundationModels), never a server, so a Transcript doesn't leave the Mac to be summarized, just as it doesn't to be transcribed. The model's context is small (4,096 tokens on macOS 26, 8,192 on macOS 27), and an hour-long meeting is far more than that. A Transcript that doesn't fit one request is cut into parts at Utterance boundaries, measured with the model's own token count. Each part is summarized, and then the part summaries are combined into one Summary. If the part summaries don't fit one request either, they are combined in rounds. Only the final request streams into the Transcript view. The earlier ones show as "Reading part n of m".

The Summary is stored with the Transcript in the Library and exported with it. Re-Finalize keeps it, the same way it keeps corrections, so the user summarizes again only when they choose to.

## Considered Options

- **Truncate long Transcripts to the context**: one request, but the end of a meeting, where decisions and action items tend to land, is lost.
- **Summarize only the first and last parts**: cheaper, but it drops the middle without telling the user.
- **A server model with a larger context**: one request for any length, but it sends the Transcript off the Mac.

## Consequences

A long Transcript takes one request per part plus the combining rounds, so it takes longer to summarize than a short one. Owners come from Speaker names, so the Summarizer keeps an owner only when it is a Speaker Label or **Me**. A generic "Speaker 2" doesn't say who will do the task, and neither does a name the model made up.
