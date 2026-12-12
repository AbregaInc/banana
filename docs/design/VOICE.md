# Offline dictation and spoken Assistant turns

See the [voice evaluation suite](VOICE-EVALS.md) for repeatable comparisons
of recognition, speaker attribution, playback, meeting questions, synthesis
and full-duplex replies. It benchmarks a later FluidAudio revision in isolation.

The keyboard mic edits the focused field. The waveform in an empty Assistant
composer starts a conversation after confirmation. These are separate gestures
because only the latter submits a question when speech stops. Dictation never
calls Assistant or a cleanup LLM. Stop inserts once through the native text
input, preserving selection replacement, bindings and undo. Cancel leaves the
draft alone. Changing focus cancels capture. A changed selection or draft
invalidates the pending edit. Secure, one-time-code, numeric and address input
are excluded. Fields with their own input accessories keep them.

An explicit first-use download precedes recording. Settings → Permissions →
Offline dictation also supports installation and removal. Use Application
Support, excluded from backup, so cache eviction doesn't strand an offline
user. Each file has a pinned revision, length and SHA-256. Partial installs
resume at file boundaries. Only a verified complete model gets a ready stamp.
The loaded model expires after 90 seconds of inactivity or a memory warning.

Spoken questions use the same selected conversation, event scope, tool
permissions, action review and model route as typed questions. A paired Mac
can answer the question. Sending audio to it would add a separate path for
private speech and introduce a network dependency. The recorder stops before
decoding, and audio is temporary. Speech synthesis reads a completed reply.
Interrupt ends playback and starts another turn. Ending voice mode stops
listening and speaking. It cannot retract a submitted question.

## Choice of recognizer

Use Cohere Transcribe 2 Nano in clean mode for the keyboard and spoken
questions. In the controlled mixture below it made 28 word errors to Parakeet’s
58. They tied on the same recordings in isolation. Parakeet had shorter
median decode times, and still supplies word timing for playback. The
simulator cannot establish Neural Engine speed or the native keyboard’s error
rate. The priority here is intelligible text with competing voices.

- [Transcribe 2 and Nano](https://docs.cohere.com/v2/docs/transcribe) and
  [the discussion](https://news.ycombinator.com/item?id=50799662) suggested
  testing automatic language detection and built-in clean transcription.
  [FluidAudio's port](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/Cohere.md)
  supports the Nano INT8 encoder and FP16 decoder in our existing Swift
  dependency. The two large files and nine smaller ones total 529,794,507
  bytes. The full checkpoint's encoder alone is about 3.7 GB. The app’s
  pinned port lacks word timings. [Newer code](https://github.com/FluidInference/FluidAudio/pull/1240)
  supports them with different model files.
- [cohere-metal](https://github.com/BradleyFarquharson/cohere-metal) and
  nanoattention are useful GPU comparisons. Mac throughput numbers don't
  predict an iPhone's time from the end of a short utterance to insertion.
  Core ML avoids an additional custom weight export, GPU kernel dependency
  and hardware-specific dispatch. The existing Parakeet v3 integration
  continues to supply timed transcripts for podcasts and voice notes.
- [Moonshine, Dictate and Spokenly](../REFERENCES.md#voice) address different
  needs. Streaming partials would favor Moonshine but require another
  runtime. Generative cleanup needs fidelity checks on negations, numbers
  and corrections. Here the recognizer handles punctuation and disfluencies
  in one pass. No model rewrites the surrounding draft.
- Full-duplex speech models would require a different inference host and
  tool bridge. This is a foreground, turn-based voice session. The microphone
  and speaker never intentionally overlap. A level-based endpoint waits for
  1.2 seconds of quiet after sustained sound. It is sensitive to background
  noise and long pauses. Use the checkmark to end a turn manually.

## Recognition comparison

Debug, arm64 iPadOS 27.0 Simulator, shared host. LibriSpeech test-other,
12 speakers, 24 clips, 122.475 seconds, 333 reference words. Automatic
language detection for Nano. Preloaded models, serial inference, first decode
included. Values exclude download, model load, resampling and UI. Percentiles
use nearest rank. Each model made different errors, with identical aggregate
word error rates. This small read-speech sample does not establish superiority
over Apple dictation. The simulator had no usable local Apple baseline.

| Recognizer | Errors | WER | p50 ms | p95 ms | p99 and max ms |
|---|---:|---:|---:|---:|---:|
| Nano clean | 18 | 5.41% | 3387 | 4896 | 6826 |
| Nano verbatim | 18 | 5.41% | 3402 | 4936 | 6753 |
| Parakeet v3 | 18 | 5.41% | 1379 | 1510 | 1778 |

Reproduce with BananaModelTests → VoiceBenchmarkTests. Set the test runner's
BANANA_VOICE_CORPUS to a local folder with these subfolders.

- `nano` contains the q8 files listed in `Banana/Voice/dictation-model.json`.
- `v3` contains Encoder, Decoder, Preprocessor and JointDecisionv3 compiled
  bundles plus parakeet_vocab.json from
  [FluidInference](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml/tree/7dd20fe6b1797d35f5e3307e8b1732d9a178edfe).
- `clips` contains 16 kHz mono WAVs and corresponding .txt references. Use
  [OpenSLR LibriSpeech](https://huggingface.co/datasets/openslr/librispeech_asr)
  revision 71cacbfb7e2354c4226d01e70d77d5fca3d04ba1, config other, split test,
  two rows at each offset 0, 250, …, 2750. Name files by unpadded row number.
  Run `python3 tools/voice/score.py <clips-folder> <test-log>`. The scorer
  folds case, removes apostrophes and splits on punctuation and whitespace.
  It rejects missing clips and duplicate observations. Keep private audio
  and transcript logs out of the repository.

## Competing speakers

An arm64 iPhone Simulator decoded the same 24 clips after adding four other
speakers at a combined level 8 dB below the target. The texts still contain
333 words. Include all errors, even the two empty Parakeet results, which
account for 18 of its 58 errors. Nano returned text on all 24. The comparison
uses identical audio for each model within a run. The clean-recording run
and this run used different simulator types and shared host loads.

| Recognizer | Errors | WER | p50 ms | p95 ms | p99 and max ms |
|---|---:|---:|---:|---:|---:|
| Nano clean | 28 | 8.41% | 3272 | 4785 | 6611 |
| Nano verbatim | 28 | 8.41% | 3564 | 5826 | 6320 |
| Parakeet v3 | 58 | 17.42% | 1417 | 7738 | 7809 |

## Short questions and spontaneous audio

A separate arm64 iPhone Simulator run used ten synthesized English requests,
26.76 seconds and 91 words in total. Word errors count literal tokens, so
rendering “seven thirty” as “7 30” costs two substitutions, dropping “um”
costs one deletion and splitting “standup” as “stand-up” costs two edits.
These differences account for all five of Nano clean’s errors. Both engines
kept the negation in a request to leave an appointment alone and both days in
a spoken correction. A user still needs to check dates, names and numbers.

| Recognizer | Errors | WER | p50 ms | p95, p99 and max ms |
|---|---:|---:|---:|---:|
| Nano clean | 5 | 5.49% | 3019 | 3470 |
| Nano verbatim | 4 | 4.40% | 2994 | 3618 |
| Parakeet v3 | 2 | 2.20% | 1361 | 1552 |

The first three [FluidAudio dictation fixtures](https://github.com/FluidInference/FluidAudio/tree/v0.18.6/Tests/FluidAudioTests/ASR/Parakeet/SlidingWindow/Fixtures)
are 16.9–21.4 seconds of spontaneous speech. All three decodes of each clip
kept the final phrase. There is no reference WER for that check.

## Running the checks

- Run the offline comparison on the original clips and separately on the
  output of `python3 tools/voice/mix.py <source-clips> <new-clips>`. The mixer
  uses NumPy and SciPy. It orders the files numerically and adds the next
  four other speakers at offsets 2, 4, 6 and 8, wrapping at the end. Each
  background clip loops as necessary. Normalize each speaker to equal RMS,
  mix the target 8 dB above their combined RMS, then scale to avoid clipping.
  This controlled speech mixture does not model a physical phone microphone.
  Run `python3 -B -m unittest discover -s tools/voice` to check the mixer and scorer.
- Set `BANANA_VOICE_APPLE_DOWNLOAD=1` on the simulator test runner to request
  missing Apple assets. SpeechTranscriber was unsupported. DictationTranscriber
  became installed but exposed no compatible audio formats on either simulator.
  The separate legacy SFSpeechRecognizer test required local recognition and
  failed to initialize with [kLSRErrorDomain 300](https://developer.apple.com/documentation/speech/sfspeechrecognitiontask/error).
  The system keyboard itself has no result in these tables.
- VoiceUITests uses synthetic transcripts for deterministic editing, permission
  denial and two-turn Assistant checks. For the download and relaunch test,
  set `BANANA_TEST_AUDIO` on the test runner to a base64 mono WAV of
  “Show my day plan”. This replaces the microphone in a Debug simulator build.
  It runs the production downloader, integrity checks, Core ML decoder,
  native insert and a separate Assistant turn with the test provider and
  muted speech synthesis. Set `BANANA_REMOVE_TEST_MODEL=1` only on a test
  simulator with a model installed for that run to verify removal in Settings.
- Physical microphone quality, background noise, Bluetooth routing, thermals,
  memory pressure, real playback and interaction timing still require phone
  validation. Dictation pauses a playing podcast. The user can resume it
  after recording.
