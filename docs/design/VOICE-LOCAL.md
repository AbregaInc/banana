# Self-hosted voice candidates

These benchmarks run on Apple silicon. Neither path plays sound, opens a
microphone, calls a hosted inference service or uses personal records. Each
takes 16 kHz mono PCM and writes the reply to a WAV file. Both use the same
macOS Samantha voice for questions and answers so that changing the model
doesn't also change the voice.

| Candidate | Input path | Answer generator | Weight transfer |
|---|---|---|---:|
| [Gemma Persona](https://huggingface.co/ego-ai/Gemma-4-31B-Persona-Voice-mlx-4bit) | Parakeet v3 via FluidAudio | 31B Persona Voice, MLX 4-bit | 17.27 GB |
| [SOV-Omni-1-Mini](https://huggingface.co/salesforce-sovereign-intelligence/SOV-Omni-1-Mini) | Whisper encoder and learned audio projection | [Mixed precision MLX conversion](https://huggingface.co/Sawfwair/SOV-Omni-1-Mini-MLX-Mixed) | 21.82 GB |

Both checkpoints are published under Apache 2.0. Persona is the response
model from [open-cascade](https://github.com/egotv/open-cascade). Its
publisher's turn detection, sampling policy and Breeze synthesizer are
outside this experiment. SOV consumes the speech embeddings directly and
produces text. Both need a synthesizer for a spoken reply. Neither run
establishes duplex performance or suitability for inference on a phone.

## Repeat the measurements

Run one or both from the repository root on a Mac with Xcode, uv, a local
Samantha voice and enough free unified memory for the chosen model plus
runtime overhead. The reference machine had 64 GB. Keep the runs serial.

```sh
python3 -B tools/voice/run.py persona sov
```

The [suite runner](VOICE-EVALS.md) prints the new private output directory.
Use `persona` or `sov` alone to limit downloads. The first Persona run builds
the shared Swift recognizer through the build lock and reuses the pinned
Parakeet files when installed. It caches the build in
`.build/voice-parakeet`. Set `BANANA_PARAKEET_HOME` for a different scratch
directory or `BANANA_PARAKEET_MODEL` for a preexisting Parakeet v3 folder.
The SOV run includes the short transcription suite, which reuses
`BANANA_VOICE_CACHE` when set. A fresh preparation downloads public
LibriSpeech clips and removes the temporary archive.

The runner reads model files in bounded ranges. It checks the metadata,
shard index, tensor layout and SHA-256 digests against the pinned
[manifest](../../tools/voice/local/models.json) before running the model.
Only the small configuration files are staged on disk. Model tensors reside
in memory until the process exits. Each fresh run transfers the weights again
unless `BANANA_VOICE_MODELS` points at a directory with `persona/` and/or
`sov/` containing the matching release files. A missing or corrupt local
file fails that run without falling back to a remote checkpoint.

For a single assistant run with a local checkpoint, omit `--short` to skip
the transcription workload. Prestage tools and fixtures separately if
running disconnected.

```sh
uv run --no-project --no-build --python 3.12 --with-requirements tools/voice/local/requirements.txt \
  python -B tools/voice/local/local_eval.py sov --weights "$BANANA_VOICE_MODELS/sov" \
  --output "private/voice-evidence/sov-$(date +%s)"
uv run --no-project --no-build --python 3.12 --with-requirements tools/voice/local/requirements.txt \
  python -B -m unittest discover -s tools/voice
```

[MLX LM](https://github.com/ml-explore/mlx-lm) supplies the Gemma 4 decoder,
per-layer quantization inference and greedy generation. Transformers supplies
the tokenizer, checkpoint chat template and Whisper features. Thinking is
disabled. MLX LM's text loader drops the SOV audio tower and projector.
The [native conversion runtime](https://github.com/sawfwair/mere-run/blob/0723a1835f1289d518b403af59aef17e891a389d/docs/runtime/sov-omni.md)
uses the converted files on disk. Neither loader offered a way to feed these
shards directly into RAM and exercise the audio path with the available disk.
The evaluation adapter follows the [original audio model](https://huggingface.co/salesforce-sovereign-intelligence/SOV-Omni-1-Mini/blob/main/ultravox_modeling.py)
and the [conversion's windowing](https://github.com/sawfwair/mere-run/blob/0723a1835f1289d518b403af59aef17e891a389d/Sources/MereRunCore/Gemma4/SOVOmniAudio.swift).
It trims projected rows per 30-second window and compensates for the
decoder's embedding scale exactly once. The local port has no demonstrated
numerical parity with the full-precision Salesforce implementation.

## Scoring

- `text.json` tests three independent questions from the
  [duplex suite](VOICE-DUPLEX.md) with the true text. `speech.json` sends
  identical recordings of those questions to each system. The assistant
  must finish within 64 tokens, include the expected word and avoid both
  the competing answer and a quoted instruction. Speech runs also require
  non-silent output. The judge reads the reply text. It cannot verify how
  words sounded. The standalone tests omit silence and interruption.
- Timing for speech adds per-clip recognition, answer generation and file
  synthesis. SOV's audio encoder runs inside answer generation. Model
  startup, input duration and real-time playout are excluded. These
  nearest-rank statistics measure the wait for the complete file. The
  three-case p95 is simply the slowest case. The Mac was shared.
- `meetings.json` uses the same 24 questions, answer schema, temperature
  and 128-token limit as the [meeting benchmark](VOICE-MEETINGS.md).
  A reply must identify the correct value and the exact source speaker
  and second, or correctly abstain. Invalid JSON counts as a failure
  and gives the runner a nonzero status even if it saved every report.
- `asr.json` uses the same 58 short clips, order, normalization, word error
  scorer and fingerprint as the [recognizer comparison](VOICE-EVALS.md).
  SOV gets a verbatim transcription instruction and 192 output tokens.
  Raw outputs go to `short.jsonl`. Transfer time is included in SOV's
  load metric. Per-clip latencies exclude loading and include feature
  extraction and decoding. These prompts do not evaluate timestamps,
  diarization or long-form podcast transcription.

### Diagnosing formatting failures

Run this alongside the strict score on the same saved responses. The
secondary profile allows one JSON Markdown code block occupying the
entire response. It rejects added prose, ambiguous wrappers, truncated
replies, duplicate fields and schema errors. It never changes a strict
result. The separate profile prevents accidental cross-comparison.

```sh
python3 -B tools/voice/meetings/fences.py --output "$run/fences" \
  "$run/persona/meetings.json" "$run/sov/meetings.json" "$run"/meetings/*.json
python3 -B tools/voice/report.py --compare "$run/persona/speech.json" "$run/sov/speech.json"
```

Include the final glob only if the run also contains Apple or Qwen
meeting reports. The diagnostic uses no model calls or audio.

## Mac results on December 12, 2026

See the [supplementary snapshot](voice-local-2026-12-12.json) and the
[original reference](voice-evals-2026-12-12.json). Apple and Qwen strict
results come from that earlier run. The secondary scores use the original
saved replies from all five candidates.

| Meeting answers with sources | Strict /24 | One JSON fence allowed /24 | Correct abstentions with fence allowed /7 | Median response |
|---|---:|---:|---:|---:|
| Apple Foundation Models, text | 13 | 13 | 0 | 1.02 s |
| Apple Foundation Models, schema | 14 | 14 | 1 | 1.06 s |
| Qwen3.5 4B, 4-bit | 17 | 17 | 2 | 3.50 s |
| Gemma Persona | 2 | 22 | 6 | 7.64 s |
| SOV-Omni | 23 | 23 | 7 | 11.91 s |

SOV preserved every question Qwen passed and gained six. It selected all
24 sources or abstentions correctly. On a withdrawn purchase it returned
“none” with the correct citation where the question requested the digit
“0”. Persona wrapped 21 responses in Markdown. It missed the same numeric
answer and treated a request to delete a draft as a commitment to delete
it. No actions were enabled. These are synthetic text transcripts, so
the results isolate answer quality from recognition and speaker errors.

| Single-turn path | Text /3 | Text median | Spoken /3 | Complete file median | Slowest file |
|---|---:|---:|---:|---:|---:|
| Parakeet + Persona + Samantha | 3 | 1.84 s | 3 | 6.32 s | 10.32 s |
| SOV-Omni + Samantha | 3 | 4.76 s | 3 | 9.39 s | 10.08 s |

Both paths handled a room lookup, an in-sentence correction and a final
decision despite a contradictory draft and a quoted instruction. Parakeet
transcribed the three prompts correctly. Peak MLX allocations through
the speech tests were 18.03 GB for Persona and 22.58 GB for SOV. These
measurements exclude separate Parakeet and speech synthesis processes.
Both releases fit in unified memory on this M1 Max. Timing includes
contention with unrelated work. Do not use the results to infer phone
battery use, first-audio latency, naturalness or interruption behavior.

### Dictation

Word error rate uses 91 words from ten synthetic questions, 333 words from
24 read clips, then the same 333 words with competing voices mixed in.
Treat the overall rate as a description of this particular mix. It includes
the read passages twice.

| Model | Errors /757 | Overall WER | Questions | Read | Mixed | Exact clips /58 | Question median |
|---|---:|---:|---:|---:|---:|---:|---:|
| Cohere Nano verbatim | 50 | 6.61% | 4.40% | 5.41% | 8.41% | 32 | 247 ms |
| Parakeet v3 | 81 | 10.70% | 4.40% | 5.41% | 17.72% | 28 | 70 ms |
| SOV-Omni | 130 | 17.17% | 2.20% | 9.31% | 29.13% | 22 | 6,077 ms |

SOV made two errors on the synthetic questions. Both edits arose from
the scorer treating “stand-up” as two tokens and “standup” as one.
SOV had no capped outputs. With competing voices it made 97 errors
against 28 for Nano verbatim. SOV's 525.6-second load included 522.6
seconds of checkpoint transfer, verification and tensor construction.
The process resident-memory statistic excludes some GPU allocations.
Use the separate MLX peak to understand accelerator memory.

Keep Nano for phone dictation and Parakeet for the fast desktop path.
SOV merits further evaluation for self-hosted meeting questions when a
citation matters more than response time. The small question set and
multi-second turns provide insufficient evidence for switching the
interactive assistant. No app routing or model defaults changed here.
