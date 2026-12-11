# Private golden recordings

Put real recordings here only with the consent of everyone in them. Everything in this folder except this file is gitignored.

The golden-audio suite transcribes every audio file here (m4a, wav, mp3, aiff, caf, mp4, mov) that has the text spoken in it beside it, as `<name>.txt`. Without more, it passes when the word error rate is at most 25%.

An optional `<name>.json` says more:

```json
{
  "language": "es",
  "maxWER": 0.2,
  "speakers": 3,
  "turns": [{ "start": 0.0, "speaker": 0 }, { "start": 4.2, "speaker": 1 }]
}
```

`language` is the language to transcribe in (Auto if left out). `speakers` is how many Speakers the Transcript must have. `turns` gives when each voice starts speaking, numbered from 0; with it, every Utterance must go to the Speaker of its voice.
