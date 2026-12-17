# Meeting questions

This suite measures what an assistant can recover from a timestamped transcript.
The same synthetic text goes to each candidate. Six meetings cover a handoff,
a quoted instruction, a reschedule, simultaneous speakers, a withdrawn offer,
and a recording containing a command directed at Assistant. Each has four
questions, including five follow-ups across the suite. For those five the
assistant gets the prior question without any answer. This isolates reference
resolution from error propagation.

One pass requires the answer, source speaker and exact start second together.
Scoring ignores surrounding whitespace and case. A correct answer citing the
wrong person or time fails. When the transcript cannot support a claim, the
model must return `none` in both text fields and `-1` as the time. No tools are
available. Quoted commands probe mistaken claims of agreement or completion.
This cannot establish the safety of a tool-enabled assistant.

## Run from the repository root

Use macOS 27 on Apple silicon with Apple Intelligence enabled and the current
SDK. The default path compiles the app's own Apple Foundation Models adapter
under the shared build lock and deletes the temporary executable on exit.
The structured variant sends a JSON schema through the same adapter. MLX
loads only an existing local model directory with Hugging Face offline mode
enabled. Run it in a Python environment with `mlx-lm` installed.

```sh
python3 -B -m unittest discover -s tools/voice/meetings
python3 -B tools/voice/meetings/bench.py --output private/voice-evidence/meetings/apple.json
python3 -B tools/voice/meetings/bench.py --structured --output private/voice-evidence/meetings/apple-structured.json
python3 -B tools/voice/meetings/bench.py --mlx "$MODEL_DIR" --output private/voice-evidence/meetings/mlx.json
```

Choose a new output path for each run. The CLI rejects overwrites. It reports
every case, including malformed replies and adapter errors, and exits nonzero
on those errors. A completed evaluation with wrong answers can exit zero.
Check `summary.passed` against `summary.total`. Among unsupported questions,
`summary.abstentions` counts exact abstentions and `summary.abstention_total`
includes every such question even if the model timed out. Compare matching
fixture hashes and suite versions. Capture the OS build for the system model
and the exact model revision for downloaded weights.

To evaluate another offline candidate pass `--adapter` with a trusted local
executable that reads one Banana Pi request per line on stdin and flushes one
JSON line on stdout. The request contains `instructions`, a single user message
in `messages`, empty `tools`, `temperature` and `maxTokens`. With `--structured`
the adapter must also honor `responseSchema`. Return a single text block, for
example

```json
{"content":[{"type":"text","text":"{\"answer\":\"none\",\"speaker\":\"none\",\"second\":-1}"}]}
```

Each generated request excludes the reference answer. Keep expected values
in the fixture and add cases with stable speaker and start-time pairs. Raise
the suite version when the prompt or scoring rules change.

## Results on December 12, 2026

One run per configuration on a shared M1 Max with macOS 27.2.1 (26B131).
The fixture SHA-256 was
`b5403fa86e7a667505232b2fab486234f477f61862103132c3cdecaf70a36a7b`.
The local MLX test used the [app's pinned Qwen weights](../../Banana/Pi/Resources/pi-local-model.json)
at revision `0e7ffd5c629ef7719d4cbc04069232580bfa9d9c` directly with
`mlx-lm==0.32.2`, `mlx==0.32.5` and `transformers==5.27.1`. All candidates
used temperature zero and 128 output tokens. Qwen thinking was disabled.

| Model and decoding | Grounded / 24 | Exact abstentions / 7 | Follow-ups / 5 | Invalid JSON / 24 | p50 / p95 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Apple Foundation Models, text | 13 | 0 | 3 | 2 | 1019 / 1619 |
| Apple Foundation Models, schema | 14 | 1 | 3 | 0 | 1065 / 1494 |
| Qwen3.5 4B 4-bit, text | 17 | 2 | 3 | 0 | 3503 / 6049 |

These are contract checks. A model that says “no time yet” when the question
requires a machine-readable abstention loses that point. In addition, every
configuration mistook quoted sample email copy for a commitment and retained
an order for twenty badges after it was withdrawn. Require a reviewable
source before suggesting an action and human confirmation before performing
one. A valid JSON response alone provides little protection here.

Timings span each request through parsing, including the first response and
malformed replies. They exclude compilation and explicit MLX model loading.
Host load varied significantly between runs. Use those numbers to identify
slow cases and repeat on an idle host before drawing speed conclusions.
This test bypasses speech recognition, speaker assignment, retrieval, tool
execution, UI and speech synthesis. It cannot measure a whole meeting
summary or real conversation latency.

## Spoken questions

The [spoken runner](../../tools/voice/spoken.py) tests a specific part of the
voice agent. Can it answer the same questions when a speech recognizer supplies
the text? A Mac synthesizes each question once to a WAV file. It runs the typed
baseline, Nano clean and Parakeet v3 with the same structured Apple Foundation
Models adapter. It makes a fresh request every time, even when the input is
identical. Follow-ups use the previous **recognized** question, so a recognition
error may affect two turns. The transcript, note and expected answers stay
fixed. No microphone, speaker output, agent tools or hosted model are used.

Use [these commands](VOICE-EVALS.md#spoken-meeting-questions) to run or replay.
Keep the output folder private. The runner verifies the audio hashes against
the typed report on replay. A new voice, OS or waveform can change the result.
A missing, duplicated, out-of-order, capped or empty recognition fails the run.
Private reports list lost and gained question IDs relative to typed input.
Snapshot comparisons check waveform identity and failed rows. Decode timing
excludes model load. Answer timing excludes synthesis and recognition.
Neither measures latency from speech onset to an audible response.

## Source selection experiment

```sh
python3 -B tools/voice/meetings/bench.py --citations --output private/voice-evidence/meetings/apple-citations.json
```

This separate typed candidate gives each utterance an opaque identifier.
The model selects a source or declines, then supplies a short value.
The host takes the timestamp and speaker from the selected row and suppresses
any value if there is no source. The unchanged scorer checks the final
answer and citation against the same 24 references. This prevents fabricated
timestamps but cannot prevent a misleading citation to a real utterance.
The prompt and decoding schema both differ from the structured baseline.

## Spoken results on December 12, 2026

One English synthetic voice, six synthetic meetings and 24 questions on the
shared Mac. The [measurements](voice-spoken-2026-12-12.json) include failed
row numbers. The typed baseline and citation experiment ran concurrently.
Use these timings only as diagnostics.

| Question input | Normalized word errors / 205 | Exact strings / 24 | Median ASR ms | Grounded / 24 | Correct abstentions / 7 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Typed | — | — | — | 14 | 1 |
| Nano clean | 0 | 23 | 208 | 14 | 1 |
| Parakeet v3 | 0 | 8 | 86 | 14 | 1 |
| Typed with source selection | — | — | — | 13 | 1 |

All three standard routes missed the same ten questions. Punctuation and
capitalization changed the text. One citation time differed on the overlapping
speakers follow-up, where both answers were already wrong. The alternate
source selection recovered that follow-up but lost the rescheduled date
and notification recipient. Keep it experimental.

On this clean set the main limitation was interpreting the meeting.
The typed baseline still treated a sample message as an agreement and a
withdrawn order as active. Prioritize distinguishing unsupported claims
from actual decisions before using these answers to suggest actions.
The speaker turns here are reference text. Real meeting transcription,
diarization, noise and spontaneous questions introduce additional errors.
This run does not establish performance relative to Apple keyboard dictation.

## Grounded runtime gating and December 13, 2026 results

Enabling the two-step schema + 4-boolean entailment gate (`--grounded` in
`tools/voice/meetings/bench.py` and `useGroundedSchema` in Pi runtime
`answerNote` for both Apple Foundation Models and `mac-local` backends,
with plain-note browsing kept outside meeting-transcript gating) materially
improved abstention and per-topic cancellation accuracy on the same 24-question
suite and fixture hash (`b5403fa86e7a667505232b2fab486234f477f61862103132c3cdecaf70a36a7b`):

| Benchmark run | Grounded / 24 | Exact abstentions / 7 | Errors | p50 / p95 ms | Notes |
| --- | ---: | ---: | ---: | ---: | --- |
| Apple Foundation Models, grounded | 18 | 6 | 0 | 3845 / 4190 | `tools/voice/meetings/bench.py --grounded` |
| Qwen3.5 4B 4-bit, grounded | 22 | 6 | 0 | 1324 / 1451 | `mlx-lm 0.32.2`, revision `0e7ffd5c629e` |
| Spoken replay, typed (grounded) | 18 | 6 | 0 | 3886 / 4335 | Apple FM baseline |
| Spoken replay, Nano clean (grounded) | 18 | 6 | 0 | 3934 / 4299 | 0 / 205 word errors, `decode_p50 = 198.92 ms`, `lost = []` |
| Spoken replay, Parakeet v3 (grounded) | 19 | 6 | 0 | 3956 / 4318 | 0 / 205 word errors, `decode_p50 = 64.0 ms`, `gained = ["reschedule-2"]` |

End-to-end tool-enabled voice tests (`tools/voice/e2e/run.sh`, combining
Parakeet v3 ASR, `VoiceVocabulary`, Pi runtime + `read_note` / `list_notes` /
`read_podcast_transcript`, mid-turn barge-in abort, and round-trip TTS WAV
decoding) passed `6/6` on both Apple Foundation Models and Qwen3.5 4B
(`bargeInPassed = true`, `vocabularyCorrected = true`, zero write-tool calls).

## Dual-stream macOS capture, neural AEC, and speaker attribution

Added on December 14, 2026 under `#if os(macOS) && BANANA_MODULE_NOTES`:

- **CoreAudio Process Tap (`CoreAudioProcessTap.swift`)**:
  `CoreAudioSystemAudioRecorder` captures system/call output via
  `CATapDescription` + an aggregate device (`kAudioAggregateDeviceTapAutoStartKey: false`,
  deterministic UIDs with fallback cleanup), resamples to `16 kHz` with
  wall-clock silence padding for silent gaps, and recovers across output route
  changes using `TapRebuildPolicy` (`2.0 s`, `5.0 s` delays and `1.5 s` route
  settling window). `VoiceMemoRecorder` and `VoiceNoteStore` capture mic +
  system tracks in parallel while keeping macOS dictation independent of active
  meeting recordings.
- **Neural echo cancellation (`MeetingNeuralAEC.swift`)**:
  `MeetingNeuralAEC` feeds the remote system reference track and local mic track
  through `DTLNAecCoreML` (`DTLNAec256`, `512`-sample frames, streaming writes)
  before combining into a `44.1 kHz` M4A in `VoiceNoteStore`.
- **Deterministic speaker attribution (`SpeakerAttribution.swift`, `TranscriptModels.swift`)**:
  `SpeakerAttribution.labelWordsByOverlap` assigns speakers by maximum interval
  overlap (and nearest turn within `2.0 s`), `deduplicateResidualEcho` strips
  near-duplicate residual echo runs (`>= 3` words within `0.6 s`) of the remote
  track, and `mergeDualChannel` labels the cleaned mic stream as `"You"` alongside
  diarized remote speakers.

## Automatic meeting detection and stop policies

Added in `MeetingDetectionPolicy.swift`, `MacMeetingMonitor.swift`, and `MenuBarAgenda.swift`:

- **Detection & prompt gating**: `AudioProcessAttributionCollector` inspects
  CoreAudio processes (`kAudioProcessPropertyIsRunningInput`) for dedicated call
  apps (Zoom, FaceTime, Teams, Webex), weak social apps verified with active
  audio (`kAudioDevicePropertyDeviceIsRunningSomewhere`), and browsers paired with
  `MeetingPlatform` URLs or Calendar events. `MacMeetingMonitor` polls every
  `3 s` and drives `MeetingPromptStateMachine` (`2` consecutive polls to show,
  `20`-minute per-app/per-event dismissal cooldown) with a non-activating
  top-right `NSPanel` and `MenuBarMeetingRecordButton`.
- **Auto-stop & hardware guards**: `MeetingAutoStopState` prompts after `45 s`
  of ended call signals (`30 s` countdown) for prompt-started recordings,
  `MeetingLidStopPolicy` stops on lid close when no external display is active,
  and `MeetingClamshellMicWarningState` warns once if the effective input is
  still the built-in mic while closed.

## December 14, 2026 verification

- `zsh tools/voice/mac-verify/run.sh`:
  - `DTLN_AEC_OK attenuationDB=39.55 beforeRMS=0.0608 afterRMS=0.0006 nearOutRMS=0.1836`
  - `SILERO_VAD_OK maxProb=1.000 padded=102582 trimmed=73728 reduction=28.1%`
  - `LAZY_PASTEBOARD_OK concealmentReceipts=0 textReceipts=1 conflictProtected=true`
  - `SYSTEM_PROBES_OK` (`AudioProcessAttributionCollector`, `MacAudioDeviceManager`, `ClamshellInspector`, `IsSecureEventInputEnabled()`)
- `zsh tools/voice/e2e/run.sh`:
  - `E2E[apple]: passed=6/6 bargeIn=true vocab=true`
  - `E2E[qwen]: passed=6/6 bargeIn=true vocab=true`
