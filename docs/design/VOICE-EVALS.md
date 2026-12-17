# Voice evaluation suite

A model has to earn its place on the task it will perform. The same utterance
can be a draft to edit, a question to answer or evidence of a meeting decision.
Score those outcomes separately. Keep the recording, prompt, judgment rules
and entire case list fixed when swapping a model.

For voice requests involving another app, the [computer use pilot](../research/COMPUTER-USE.md)
tests whether a self-hosted model can select a control or stop when the
target is ambiguous, unavailable or disabled. It takes text as input so
recognition errors and action selection can be measured separately.

## Run from the repository root

Use an Apple silicon Mac with Xcode, Python 3.11+, uv, ffmpeg and a local English
system voice. The runners use local inference, public test audio and invented
records. First use downloads packages and model weights. Keep outputs under
ignored `private/`. This suite never needs a physical device, app windows, a
live microphone, access to your records or calls to a hosted model.

```sh
python3 -B tools/voice/run.py asr --profiles smoke --models parakeet nano-clean
python3 -B tools/voice/run.py asr --target phone --profiles smoke --models parakeet nano-verbatim
python3 -B tools/voice/run.py asr tts meetings duplex --moonshine --mlx "$MODEL_DIR"
```

The first two commands are wiring checks. The third runs the Mac suites in
sequence, including both full recordings, and can take many minutes. Omit
`--mlx` if no local MLX model directory is available. The ASR runner caches
models, fixtures and scratch builds in `.build/voice-eval` or a dedicated
`BANANA_VOICE_CACHE`. The first preparation needs about 2 GB plus build space.
Duplex adds a temporary 6.53 GB model plus dependencies. Run one session at a
time in the same cache. The `phone` and `pad` targets use a standalone Swift
executable in a pooled simulator. Other suites run on the Mac.

Each invocation prints a new output directory. `--output` accepts a fresh
directory. A failed adapter leaves evidence and a nonzero status. The runner
continues independent jobs. For example, missing Apple assets produce a failed
probe. Invalid meeting replies count as misses even if the engine produced them
quickly. Inspect stderr and the individual logs before interpreting the snapshot.
A completed job with a wrong answer can exit successfully.

### Spoken meeting questions

Run the [spoken meeting evaluation](VOICE-MEETINGS.md#spoken-questions)
on a Mac with a local English system voice and Apple Intelligence available.
The first command creates a new run and prints its directory. Use that
directory for `$run` in the second command to reuse the same waveforms.

```sh
python3 -B tools/voice/run.py spoken
python3 -B tools/voice/run.py spoken --spoken-replay "$run/spoken"
```

### Additional voice candidates

Use `python3 -B tools/voice/run.py persona sov` for the two large
[local models](VOICE-LOCAL.md). This explicitly opts into about 39 GB of
weight transfers per run. Both use the same meeting questions and
single-turn prompts. SOV also takes the 58-clip transcription test.
All inference stays local. These jobs write speech to files without playback.

### Compare runs

```sh
python3 -B tools/voice/report.py --compare "$run/asr/mac-call-parakeet.json" "$run/asr/mac-call-nano-sliding.json"
python3 -B tools/voice/report.py --against docs/design/voice-evals-2026-12-12.json --reference "asr mac call parakeet" "$run/asr/mac-call-nano-sliding.json"
python3 -B tools/voice/report.py --against "$previous/snapshot.json" "$run"/*/*.json
python3 -B tools/voice/report.py --snapshot "$run/selection.json" "$run"/tts/*.json
```

Use `--compare` to put a candidate against a reference on the same task.
Supply `--reference` to compare just one entry from an existing snapshot
against a new candidate. Without it, `--against` expects every named run
in the prior snapshot. Extra candidates appear separately. The report rejects duplicate
observations, mismatched cases, fixture changes and incompatible protocols.
A lost pass or worse quality metric exits nonzero even when another score
improves. Review the one-based row numbers in private JSON to understand
losses. Speed, load and memory differences are diagnostic on shared hardware.
Choose an explicit new snapshot file to preserve old results. A snapshot
contains aggregate measurements and failed row numbers, with no audio,
generated responses or transcripts. Only use public model labels there.

When a fixture, prompt, scorer or execution policy changes, increment the suite
version and rerun both sides. Preserve old fixtures when extending coverage.
The [December reference](voice-evals-2026-12-12.json) is a record of observed
results. It includes failures and does not set acceptable product quality.

### Tests without inference

```sh
uv run --no-project --python 3.11 --with-requirements tools/voice/asr/requirements.txt python -B -m unittest discover -s tools/voice
uv run --no-project --python 3.11 --with-requirements tools/voice/asr/requirements.txt python -B -m unittest discover -s tools/voice/asr
```

The [app tests](VOICE.md#running-the-checks) separately cover keyboard focus,
sensitive fields, insertion, permissions, download, offline relaunch and
Assistant turns. Test recognition on recorded audio before running the app
checks. A faster decoder still fails the user if dictation submits the draft,
loses a correction or inserts in the wrong field.

## Transcription and playback

The Swift runner pins [FluidAudio](https://github.com/FluidInference/FluidAudio/tree/21da845be254c736aa7f02e68e0b5e129f8deb6f)
in a scratch package. This revision includes the newer
[Cohere alignment heads](https://github.com/FluidInference/FluidAudio/pull/1240).
The app still uses its own release pin and smaller dictation download.
[Transcribe 2 Nano](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml/tree/98f452ae43451bd13c66d9a9ef697f439c5e8a61/q8)
uses encoder v3, decoder v4, word timings and automatic language detection.
Clean and verbatim choose quiet boundaries within 20 seconds. Sliding uses
verbatim text and overlapping 35-second windows, advancing by 30 seconds.
[Parakeet v3](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml/tree/7dd20fe6b1797d35f5e3307e8b1732d9a178edfe)
uses the app's file path and token grouping. Both sets of model files have
SHA-256 manifests. Apple SpeechTranscriber and DictationTranscriber use installed
en-US assets only. Neither is a direct test of typing with the system keyboard.

- **Short** includes ten synthetic app questions, 24 clips from 12 speakers
  in [LibriSpeech test-other](https://openslr.org/12) (CC BY 4.0), and the same
  clips with four other voices mixed in at an aggregate +8 dB target advantage.
  The IDs are pinned. See the [mixture recipe](VOICE.md#competing-speakers).
  The synthetic voice depends on the Mac. Exact audio and reference hashes
  govern comparison. Smoke selects two questions and one read/mixed pair.
- **Call** uses the complete 2,458.9-second, eight-speaker recording 4330115
  from [Rev's Earnings-21 corpus](https://github.com/revdotcom/speech-datasets/tree/c05ab6fd8b4b627d123c922a22a39e993dd37635/earnings21)
  and a separate **holdout** using the 1,097.1-second recording 4386541
  with [CC BY-SA 4.0 reference files](https://github.com/revdotcom/speech-datasets/blob/c05ab6fd8b4b627d123c922a22a39e993dd37635/earnings21/LICENSE.md).
  These test long files, names, numbers and turns. They cannot represent every
  podcast mix or in-room meeting. Audio and reference text stay local.
- **Word error rate** sums word insertions, deletions and substitutions across
  each group and divides by reference words. Case, punctuation and apostrophes
  are normalized with the app benchmark scorer. Numbers are literal. This is
  stricter than treating “4” and “four” alike. No vendor-specific alternatives
  or official Earnings-21 normalization are used. ASR passes count exact clips.
- **Timing** matches first tokens of consecutive speaker runs in the reference
  transcript to its RTTM segment starts. Align normalized timed words using a
  longest common subsequence. Count all reference starts in the half-second hit rate.
  Median and p95 absolute offsets include matched starts only. Repeated words,
  missing introductions and imperfect reference boundaries limit precision.
  An unmatched turn is never a zero-millisecond seek. The densest two-second
  window counts timed word starts, excluding punctuation and the right edge.
  Inspect unusually high counts for words squeezed into too little audio. Check missing timestamps,
  decoder caps and alignment warnings alongside the text error rate.
- **Speaker separation** uses FluidAudio's default offline diarizer and a 10 ms
  activity grid, including overlap and silence with no forgiveness collar. The
  optimal one-to-one mapping maximizes shared speech time. Error duration
  includes misses, false alarms and speaker confusion, divided by reference
  speaker time. No speaker count or identities are supplied.
- **Playback** passes the raw word and speaker times into the app's
  [Transcript.index and Diarization.label](../../Banana/Model/TranscriptModels.swift).
  Half a second into each turn (or halfway through a very short turn), the
  highlighted token must align to text in that same turn. Separately, assign
  anonymous labels one-to-one to maximize correctly attributed aligned words.
  Report the count over all reference words. A missing word or label earns no
  credit. This optimistic mapping cannot establish anyone's identity.
- **Cost** measures monotonic wall time from file input to decoded text and
  timings, including resampling. Initialization is separate. The first decode
  counts. Apple initializes a new analyzer per file. Quantiles use nearest rank.
  Peak RSS reflects the benchmark process only, excluding external services.
  Real-time factor divides processing seconds by audio seconds.

To add another recognizer, implement the same file-to-`Decode` interface in
[main.swift](../../tools/voice/asr/main.swift), register the ID in
[bench.py](../../tools/voice/asr/bench.py) and pin any new weights. Include
untimed words in the transcript. Never invent timestamps to fill gaps.
[Moonshine](VOICE-MOONSHINE.md) shows how to feed streaming audio in Python
and score it against the same files.

## Other evaluations

| Question | Evidence |
|---|---|
| When does a reply become audible and which words survive? | [Apple and Phonon](VOICE-TTS.md) |
| Can a model answer a follow-up and cite the speaker and second? | [Apple Foundation Models and Qwen](VOICE-MEETINGS.md) |
| Can you correct or interrupt the agent while it speaks? | [AmphionLive replay and access limits for other candidates](VOICE-DUPLEX.md) |

## December 12, 2026 run

Shared M1 Max, macOS 27.2.1, release Swift benchmark. Report percentages
as errors per 100 reference words. Short groups have 91, 333 and 333 words
respectively. Prompt processing times measure the entire clip without pacing.
The streaming engine can do some of that work while a person speaks.

| Model | Prompts | Read | Competing voices | Prompt p50 / p95 ms |
|---|---:|---:|---:|---:|
| Parakeet v3 | 4.40% | 5.41% | 17.72% | 70 / 87 |
| Nano clean | 5.49% | 5.41% | 8.41% | 201 / 250 |
| Nano verbatim | 4.40% | 5.41% | 8.41% | 247 / 326 |
| Nano sliding | 4.40% | 5.41% | 8.41% | 209 / 237 |
| Moonshine Medium Streaming | 5.49% | 9.01% | 46.55% | 575 / 1,213 |

Every recognizer preserved the negation and the corrected day in the synthetic
examples. The two Nano verbatim configurations use identical chunking for short
clips. Their different speeds illustrate shared-host variance. The Apple probes
returned `supported` without installed assets on the Mac. These numbers cannot
establish superiority to Apple's keyboard. Use the earlier
[simulator comparison](VOICE.md#recognition-comparison) as a separate run.
Those timings and prompts came from a different build and execution environment.

On the 41-minute recording there were 6,690 normalized words. All engines
produced monotonic word starts, with no capped windows or alignment warnings.
The timed transcript had the same word error rate as the full text in each case.

| Model | Errors | WER | Decode s | Hits within 500 ms | Matched | Median / p95 offset ms |
|---|---:|---:|---:|---:|---:|---:|
| Parakeet v3 | 598 | 8.94% | 11.0 | 34/43 | 38/43 | 269 / 1,212 |
| Nano clean | 572 | 8.55% | 70.7 | 31/43 | 35/43 | 49 / 1,532 |
| Nano verbatim | 413 | 6.17% | 80.0 | 34/43 | 38/43 | 48 / 1,532 |
| Nano sliding | 384 | 5.74% | 71.6 | 34/43 | 38/43 | 49 / 1,532 |

Overlapping verbatim windows gave the fewest word errors. Sliding reduced
errors by 214 versus Parakeet, with longer processing and a worse p95
offset on the matched starts. First loads also differed substantially.
Nano verbatim loaded in 39.7 seconds on its first use and the later Nano
configurations reused system caches. Parakeet's first load took 26.5 seconds.
Treat load and throughput as separate costs. Repeat on a quiet host and
across multiple recordings before choosing a replacement.

The speaker model found four speakers against eight annotated speakers,
with a diarization error rate of 17.35%. Even an accurate word transcript
can misstate who committed to a task. Keep meeting capture separate from
commands. Show the source utterance and require approval for any action.

### Second recording

The shorter call adds 2,781 reference words and 17 speaker turns. It was
chosen by duration after seeing the first result. Both calls come from the
same corpus. Model load was excluded and caches were warm.

| Model | Errors | WER | Decode s | Hits within 500 ms | Matched | Median / p95 offset ms |
|---|---:|---:|---:|---:|---:|---:|
| Parakeet v3 | 338 | 12.15% | 4.4 | 15/17 | 16/17 | 214 / 980 |
| Nano clean | 244 | 8.77% | 31.0 | 15/17 | 16/17 | 43 / 1,190 |
| Nano verbatim | 184 | 6.62% | 31.7 | 15/17 | 16/17 | 43 / 1,190 |
| Nano sliding | 134 | 4.82% | 30.8 | 14/17 | 16/17 | 45 / 4,460 |

This time speaker separation found all five speakers, with 4.91% diarization
error. Sliding again had the lowest WER but placed a reply at 886.43 seconds
against the reference 890.89 seconds. It assigned 22 word starts to two seconds.
The pause-aligned verbatim run peaked at 14. The density diagnostic was added
after inspecting this discrepancy, with the raw runs preserved. There is no
universal cutoff. Check both overlap handling and true speech rate.

For text-only analysis, sliding is the strongest of the tested long-file
settings. For highlighted playback, prioritize pause-aligned verbatim in
further testing. It matched Parakeet's half-second hit count on both calls.
Keep Parakeet available until timing outliers and the extra processing cost
are understood on the intended platforms.

### Simulator checks

The pooled iPhone simulator ran Parakeet, Nano clean and Nano verbatim.
The pooled iPad simulator ran Parakeet and Nano sliding. Each processed
four real WAV inputs through the release Swift runner. All five runs yielded
timed words without caps or alignment warnings. Each preserved the two app
prompts exactly after normalization and made errors on both versions of the
read clip. The iPhone simulator reported Apple speech recognition unsupported
and dictation supported without installed assets. No assets were installed.

These smoke cases check inference and data flow. The comparisons above use
the larger Mac profiles. The [saved snapshot](voice-evals-2026-12-12.json)
contains the Mac profiles only. Simulator observations are kept separately to
avoid comparing simulator timing with Mac or phone hardware.

### Playback and attribution

Both Swift playback passes used the same per-recording speaker segments across
all recognizers. Highlights count reference turns where the app selected a
matching word from the correct turn. Attribution counts reference words with
both matching text and the correct speaker under optimal relabeling.

| Model | Call highlights | Call attribution | Holdout highlights | Holdout attribution |
|---|---:|---:|---:|---:|
| Parakeet v3 | 34/43 | 4,746/6,690 (70.94%) | 13/17 | 2,214/2,781 (79.61%) |
| Nano clean | 34/43 | 5,286/6,690 (79.01%) | 13/17 | 2,523/2,781 (90.72%) |
| Nano verbatim | 33/43 | 5,396/6,690 (80.66%) | 13/17 | 2,584/2,781 (92.92%) |
| Nano sliding | 34/43 | 5,401/6,690 (80.73%) | 14/17 | 2,575/2,781 (92.59%) |

Parakeet left 762 and 325 aligned words without a speaker when the app checked
their midpoints. The corresponding counts for Nano sliding were 136 and 52.
Investigate timestamp conventions and words spanning long pauses before
adjusting label assignment. Filling every gap with the nearest speaker could
introduce confident misattribution.

Across both calls Nano sliding made 518 errors versus Parakeet's 936 over
9,471 words. Decode time was 102.4 versus 15.3 seconds. Test more recordings
and languages before generalizing, especially overlapping talk and quiet voices.

## Custom vocabulary ASR benchmark

To evaluate custom vocabulary extraction, dictation biasing, and decode-time vs
post-decode correction, [run.sh](../../tools/voice/vocab/run.sh) benchmarks
24 macOS `say` utterances (12 positive meeting and dictation prompts spanning
25 targets across `person`, `organization`, `acronym`, `technical`,
`domainWord`, and `phrase` categories; plus 12 negative controls with
phonetic traps and zero target terms) across vocabulary sizes `V = 25`, `100`,
and `250` (with 234 non-overlapping distractors from
[corpus.json](../../tools/voice/vocab/corpus.json)). Runs are serialized on the
shared Mac host using `FluidAudio`, `mlx-lm` (`Qwen3.5-4B-4bit`), and
`mlx-audio` (`Qwen3-ASR-0.6B-6bit`), scored by
[bench.py](../../tools/voice/vocab/bench.py). Raw JSON and Markdown outputs
stay under gitignored `private/voice-evidence/vocab-bench/`.

`VoiceVocabulary.correct` (`*-post` and downstream of CTC rescoring) keeps
phrase terms unsplit, preserves mid-word uppercase vowels in phonetic/consonant
skeletons (`SwiftUI`), restricts distance-2 matches to terms of length >= 8, and
joins split CamelCase and letter-digit compounds (`CoreML`, `KestrelDB`,
`HeliosBio`, `SOC2`, `FluidAudio`, `SwiftUI`). Before that fix, aggressive
CTC defaults (`cbw = 4.5, minSimilarity = 0.50..0.60`) injected 3–5 false
positives across 12 negative controls on Parakeet (`Neg WER 4.02% -> 7.47%`)
and 6–7 false positives on Cohere Nano (`Neg WER 2.87% -> 8.05%`), while naive
distance-2 matching overwrote ordinary words such as `"swift"`.

| Configuration | V=25 Pos WER | V=25 Recall | V=250 Pos WER | V=250 Recall | V=250 Neg WER | V=250 FP | p50 ms (V=25 / 250) | Peak RSS MB |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `parakeet-base` | 29.19% | 36.5% | 29.19% | 36.5% | 4.02% | 0 | 104 / — | 522.5 |
| `parakeet-post` | 13.04% | 75.0% | 13.04% | 75.0% | 4.02% | 0 | 105 / 112 | 522.5 |
| `parakeet-ctc-dictation` (`cbw=0, sim=0.70`) | 6.83% | 88.5% | 6.83% | 88.5% | 4.02% | 0 | 123 / 161 | 522.5 |
| `parakeet-ctc-meeting` (`cbw=1.5, sim=0.65`) | 6.21% | 90.4% | 6.21% | 90.4% | 4.02% | 0 | 122 / 157 | 522.5 |
| `parakeet-ctc-default` (`cbw=4.5, sim=0.50..0.60`) | 3.73% | 94.2% | 4.97% | 94.2% | 7.47% | 5 | 130 / 180 | 522.5 |
| `cohere-nano-base` | 25.47% | 44.2% | 25.47% | 44.2% | 2.87% | 0 | 255 / — | 430.9 |
| `cohere-nano-post` | 8.07% | 86.5% | 8.07% | 86.5% | 2.87% | 0 | 255 / 261 | 430.9 |
| `cohere-nano-ctc-c10-s65` (`cbw=1.0, sim=0.65`) | 3.73% | 96.2% | 3.73% | 96.2% | 2.87% | 0 | 278 / 308 | 430.9 |
| `cohere-nano-ctc` (`cbw=4.5, sim=0.50..0.60`) | 3.73% | 96.2% | 4.97% | 96.2% | 7.47% | 6 | 280 / 322 | 430.9 |
| `cohere-nano-qwen-repair` (`Qwen3.5-4B`) | 4.35% | 88.5% | 8.70% | 78.8% | 3.45% | 1 | 885 / 2,422 | 2,867.3 |
| `qwen3-asr-base` (`0.6B-6bit`) | 32.92% | 23.1% | 32.92% | 23.1% | 2.87% | 0 | 149 / — | 1,676.6 |
| `qwen3-asr-context` (`0.6B-6bit`, `hotwords`) | 17.39% | 63.5% | 23.60% | 57.7% | 1.72% | 0 | 211 / 463 | 1,676.6 |

| Model (V=250) | Person | Organization | Acronym | Technical | Domain | Phrase |
|---|---:|---:|---:|---:|---:|---:|
| `parakeet-ctc-meeting` | 92% | 75% | 80% | 100% | 100% | 100% |
| `parakeet-ctc-dictation` | 83% | 75% | 80% | 100% | 100% | 100% |
| `cohere-nano-post` | 100% | 62% | 90% | 75% | 100% | 88% |
| `cohere-nano-ctc-c10-s65` | 100% | 88% | 90% | 100% | 100% | 100% |
| `qwen3-asr-context` | 67% | 0% | 70% | 62% | 83% | 62% |

- **Model selection finding:** Cohere Transcribe 2 Nano has no native prompt or
  vocabulary parameter, and Qwen3-ASR (`0.6B-6bit`) degrades as hotword count
  grows (`63.5% -> 57.7%` canonical recall from `V = 25 -> 250` while latency
  more than doubles from `211` ms to `463` ms at `1.68` GB RSS). By contrast,
  pairing the primary ASR decoder with calibrated CTC acoustic rescoring
  (`cbw = 1.0..1.5, minSimilarity = 0.65`, or `cbw = 0, minSimilarity = 0.70`
  for dictation) plus compound-aware `VoiceVocabulary` post-correction scales
  flatly to `V = 250` with **zero false positives** on all tested phonetic traps:
  `parakeet-ctc-meeting` (`90.4%` recall, `3.45%` meeting WER, `122–157` ms p50)
  for Mac/Parakeet paths, `cohere-nano-post` (`86.5%` recall, `8.07%` WER,
  `255–261` ms p50, `0` extra weights) for iOS dictation today, and
  `cohere-nano-ctc-c10-s65` (`96.2%` recall, `3.73%` WER, `0` FP) as a clear
  future upgrade once upstream Cohere word-alignment heads ship in the pinned app
  dependency. LLM repair with `Qwen3.5-4B` achieved strong recall at `V = 25`
  (`0` FP, `4.35%` WER) but added `885–2,422` ms p50 latency, `2.87` GB RSS, and
  introduced false positives once distractor lists reached `V = 100+`.
