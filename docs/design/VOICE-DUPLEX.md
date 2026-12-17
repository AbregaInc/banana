# Spoken Assistant replay

Use this test to decide whether a model is worth wiring into Assistant. It exercises
audio input, reply generation, speech output and interruption together on the Mac.
The records are synthetic. The test never opens a microphone, calls tools or sends
audio to a service. The model gets a fixed read-only calendar and meeting excerpt.
This isolates whether the conversation preserves facts after retrieval. Permission
checks, retrieval, acoustic echo and the phone-to-Mac link still need separate tests.

## Repeat

Use an Apple silicon Mac with uv and the Samantha system voice available. From the
repository root, choose a fresh output directory. The wrapper sets up a temporary
Python 3.12 environment, fetches pinned [AmphionLive code](https://github.com/AmphionTeam/AmphionLive/tree/7684d3846e4492e2b169816c6260e3509b86a153/mac)
and a [6.53 GB MLX bundle](https://huggingface.co/AmphionLive/AmphionLive-1.0-1.7B-MLX-4bit/tree/25fc7abe8623045514ef7684cd5e1557e00737c6),
then checks every weight file against its upstream checksum. AmphionLive, Qwen and
the Dots Talker use Apache 2.0, the chat template uses MIT and the Nemotron encoder
uses OpenMDW 1.1. See the notices in the bundle.

```sh
python3 -B -m unittest discover -s tools/voice -p test_benchmark.py
tools/voice/duplex/run.sh "private/voice-evidence/duplex-$(date +%s)"
```

The wrapper cleans up temporary files on exit. To retain weights for further runs,
set `BANANA_AMPHION_MODEL` to a new directory or an already downloaded bundle.
For offline replay, use the pinned runtime, Python dependencies in `run.sh` and
local weights. Set `PYTHONPATH` to the upstream `mac` directory and invoke
`benchmark.py --model DIR --out NEW_DIR --label NAME` directly.

The JSON records aggregate metrics and per-case replies. The 48 kHz WAVs
concatenate generated audio patches for listening. They omit gaps between patches.

## Interpretation

- The replay feeds 80 ms frames of mono 16 kHz PCM. It trims quiet edges of each
  generated question, prefixes 320 ms of silence and allows 12 seconds of input
  after the final question. A separate four-second silence check detects unsolicited
  responses. The input digest covers prompts, scoring cues and exact audio bytes.
- Each question must elicit a non-silent patch and a completed reply containing
  the expected word. The score rejects a competing answer, the trigger word from
  quoted instructions and any tool call. These are narrow lexical checks on model text.
  They cannot judge meaning or whether the synthesizer spoke the words correctly.
- First audio is the estimated time from the end of the question to the first output
  patch containing a sample at least 260 in absolute PCM16 amplitude. Each frame
  waits for its input and any accumulated inference backlog. Percentiles use nearest
  rank on responding cases only. Check the reply count for missing outputs. Model
  loading is separate. The first case includes first-use frame processing.
- The interruption starts on a frame boundary at least 480 ms after the first
  audible patch becomes available. If the first patch takes 12 seconds or more,
  the case fails without injecting a second question. The model must yield and
  produce a second spoken answer. The yield delay measures the model event.
  Speaker buffers can add further delay.
- Real-time factor is total frame computation divided by all replayed input time,
  including silence. A value above one means sustained backlog. Below one can
  still hide stalls during speech. Measure on the same host without competing work
  before attributing a timing change to a model. The runner limits MLX's cache
  of recycled buffers to 128 MiB. Peak MLX allocation excludes cached memory.

To test a new engine, reuse `fixtures`, `replay` and `summarize`. Give each case
an independent session with the same `SYSTEM` context. Adapt the model's frame API
to the fields read in `replay` and use a distinct label for each weight revision,
quantization and synthesizer. Keep the full case set, including no-reply failures.

## Mac results

On an M1 Max running macOS 27.2.1, the pilot used the default MLX cache,
AmphionLive 1.0 1.7B at four bits and the bundled Dots voice. Three of five
checks passed. The model retrieved the calendar room and meeting decision and
stayed quiet on silence. It returned both rooms after a self-correction. After
the interruption it gave the wrong room. The first non-silent output across
four questions took 4,516 ms at p50 and 12,369 ms at p95. Frame processing
took 2.777 times the replayed duration. This shared Mac had other active jobs.

The replay with the 128 MiB cache cap also passed three of five checks. It
again included both rooms. When interrupted with a question about the room it
invented a deadline. Processing took 2.572 times the replayed duration. First
audio took 5,448 ms at p50 and 9,432 ms at p95. The model loaded in 5,580 ms.
Peak MLX allocation was 5.36 GB. The estimated delay before yielding reached
29,703 ms because the serial model could not keep pace with incoming frames.
The interruption is scheduled relative to audio availability, so the same
fixtures can interact with a different part of the answer on each run.

Keep the existing voice assistant for now. These results apply to serial
replay with the bundled Dots voice. The [upstream Mac example](https://github.com/AmphionTeam/AmphionLive/blob/main/mac/README.md)
also offers Qwen3-TTS, which needs separate timing and quality measurements.

## Additional candidates

[Gemma Persona and SOV-Omni](VOICE-LOCAL.md) now run on the Mac. Their answers
can be rendered to speech, but neither model provides the streaming speech
output and interruption protocol scored here. Compare their answers on the
same three single-turn questions and the same 24 meeting questions.

The suite is self-hosted only. The December review found no public
downloadable weights for either of the following candidates.

- [Familiar-1](https://familiar.io/pricing) offers an enterprise on-premises
  deployment. Its [self-service API](https://familiar.io/docs) uses a hosted
  WebRTC session. Revisit if we can run a licensed local deployment.
- [Bland Oatmeal](https://docs.bland.ai/api-v1/post/oatmeal) simulates a caller
  through a hosted WebSocket. Even with a local release its role would be to
  drive a test. Score the assistant answering that caller separately.
