# Streaming Moonshine speech recognition

Use [Moonshine Medium Streaming English](https://github.com/moonshine-ai/moonshine/blob/main/docs/models/available-models.md)
for the short profile on the same Mac and WAV files as the other recognizers.
The [Python binding](https://github.com/moonshine-ai/moonshine/blob/main/docs/using/transcription.md)
at 0.1.6 selects the MIT-licensed 245M model with the `quantized_26_11_02`
English assets. Its native downloader checks the catalog's file sizes and
CRC32C checksums. It caches roughly 260 MiB under the fixture root.

## Replay

After the ASR fixture run, point `root` to the same folder containing
`refs.json` and `audio/`. Use a fresh report directory. The second command
scores the raw observations with the same scorer and fixture digest as the
other short runs.

```sh
root=${BANANA_VOICE_CACHE:-.build/voice-eval}
out="private/voice-evidence/moonshine-$(date +%s)"
nice -n 10 uv run --no-project --no-build --python 3.11 --with moonshine-voice==0.1.6 \
  --with numpy==2.4.6 python -B tools/voice/asr/moonshine.py --root "$root" --output "$out"
uv run --no-project --no-build --python 3.11 --with-requirements tools/voice/asr/requirements.txt \
  python -B tools/voice/asr/bench.py --root "$root" --output "$out" --score-only --models moonshine --profile short
python3 -B -m unittest discover -s tools/voice/asr -p test_moonshine.py
```

Load the recognizer once with the ONNX Runtime CPU provider. Create an
independent stream per clip. Supply 80 ms blocks of mono 16 kHz PCM and
a final short block if needed. Partial updates use the binding's 500 ms
minimum interval. On stop, concatenate final lines in order and retain
empty transcriptions for scoring. The adapter excludes the call because
this configuration collects no word timings or speaker labels.

The timer includes WAV reads, conversion, all streaming passes and final
flush. Audio is fed as quickly as the engine accepts it. Comparing this
number with a batch decode measures whole-clip work. End-of-speech
responsiveness and first partial latency need paced input. Process peak
memory includes Python and the native runtime. Neither timing nor memory
here establishes iPhone performance.

## First run

On the shared arm64 Mac, startup took 141 ms after model retrieval. Total
processing took 67.21 s for 274.14 s of audio. Process peak RSS reached
1,113,751,552 bytes. Nineteen of 58 clips matched exactly after normalization.

| Short profile | Clips | Word errors | WER | p50 ms | p95 ms |
|---|---:|---:|---:|---:|---:|
| Assistant prompts | 10 | 5 / 91 | 5.49% | 575 | 1,213 |
| Read speech | 24 | 30 / 333 | 9.01% | 876 | 2,337 |
| Same readings with competing speech | 24 | 155 / 333 | 46.55% | 989 | 3,821 |

The competing voices added 125 word errors on the paired recordings. Retest
this condition before considering Moonshine for dictating near other speakers.
The fixed mixture is a stress test and does not reproduce a phone microphone.

Fixture SHA-256 for this run was
`7ebb1dc67235a825c19b19026ad45e52ac83f77b72b2cbef698b5bb62925c952`.
