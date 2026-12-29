# Offline dictation and spoken Assistant turns

See the [voice evaluation suite](VOICE-EVALS.md) for repeatable comparisons
of recognition, speaker attribution, playback, meeting questions, synthesis
and full-duplex replies. It benchmarks a later FluidAudio revision in isolation.

Dictate edits the focused field. It turns into Insert on the same edge.
Cancel is on the opposite edge. The Mac panel stays a fixed width while
speech arrives. It avoids the insertion point when the target supplies its
bounds. A microphone in the Mac message composer can append to a draft.
Only the waveform in an empty Assistant composer starts a conversation
after confirmation. That mode submits a question when speech stops.
Dictation never calls Assistant or a cleanup LLM. Stop inserts once through
the native input, preserving selection replacement, bindings and undo.
Cancel leaves the draft alone. Changing focus cancels keyboard capture.
A changed selection or draft invalidates the pending edit. Secure,
one-time-code, numeric and address input are excluded. Fields with their
own input accessories keep them.

Settings → Dictation → Download and optimize prepares the model without
requesting microphone access. An installed copy can be optimized here
after an OS or model change. If setup stops after file verification,
retry prepares the local recognizer without repeating the transfer.
Settings shows Optimized after a successful warmup for this model and OS.
Only a verified, complete model gets a file stamp. Use Application Support,
excluded from backup. Each file has a
pinned revision, length and SHA-256. Partial installs resume at file
boundaries.

On activation, eligible devices prepare an installed model with one second
of synthetic silence if the revision, precision or OS changed. This uses
only local files, without opening an audio session or requesting access.
It requires existing microphone permission, foreground activity, no active
voice session, normal power and thermal conditions, and at least 2 GiB of
memory headroom. A recent memory warning defers the work. Speculative
loads expire after a minute. Demand extends residency to ten minutes.

Starting from a mic requires an explicit download if the files are missing.
In the app, permission is requested as this download begins. Once the
download is verified, an authorized foreground recording can begin while
the recognizer warms. The capture retains the opening samples. Stop releases
the microphone before final decoding. A denied request, cancelled session
or inactive mobile app cannot resume recording automatically. A system
shortcut download on Mac ends at Ready and waits for the next shortcut.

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
  [FluidAudio's port](https://github.com/FluidInference/FluidAudio/blob/v0.18.7/Documentation/ASR/Cohere.md)
  (`0.18.7`) supports the Nano INT8 `v3` encoder (`x * x` Neural Engine fix +
  alignment states), FP16 `v4` cache-external decoder, and word timestamp /
  alignment heads (`cohere_alignment_head` + `alignment_tokenizer.json`). The
  17 pinned files total `585,262,001` bytes in `Banana/Voice/dictation-model.json`,
  and obsolete legacy bundles are removed after verified installs. The full
  checkpoint's encoder alone is about 3.7 GB.
- [cohere-metal](https://github.com/BradleyFarquharson/cohere-metal) and
  nanoattention are useful GPU comparisons. Mac throughput numbers don't
  predict an iPhone's time from the end of a short utterance to insertion.
  Core ML avoids an additional custom weight export, GPU kernel dependency
  and hardware-specific dispatch. Parakeet TDT v3 supplies timed transcripts
  for meetings, voice notes, and `.parakeet`-routed podcasts, while
  `ParakeetVocabularyBooster` automatically fetches `parakeet-ctc-110m-coreml`
  (`102,802,455` bytes, backup-excluded) for acoustic vocabulary rescoring across
  dictation, meetings, voice notes, and podcasts.
- [Moonshine, Dictate and Spokenly](../REFERENCES.md#voice) address different
  needs. Streaming partials would favor Moonshine but require another
  runtime. Generative cleanup needs fidelity checks on negations, numbers
  and corrections. Here the recognizer handles punctuation and disfluencies
  in one pass. No model rewrites the surrounding draft.
- Full-duplex speech models would require a different inference host and
  tool bridge. This is a foreground, turn-based voice session. The microphone
  and speaker never intentionally overlap. A level-based endpoint tracks the
  ambient noise floor with hysteresis (`enterThreshold = max(-38, noiseFloor + 10)`)
  and waits for 1.2 seconds of quiet after sustained sound. It is sensitive to
  background noise and long pauses. Use the checkmark to end a turn manually.

## Cross-platform integration and vocabulary

- iOS, iPadOS, and macOS share `DictationModel` (Cohere Transcribe 2 Nano q8
  with alignment heads across all Apple platforms, auto-installing
  `parakeet-ctc-110m-coreml` alongside dictation or via non-blocking
  `VoiceSession` background prefetch), `VoiceVocabulary` (user-managed terms
  synced across screens, derived personal vocabulary snapshot, unsplit multi-word
  phrase matching, CamelCase and letter-digit compound joining for tokens such as
  `CoreML`, `KestrelDB`, and `SOC2`, upper-case mid-word vowel preservation in
  phonetic skeletons, and `maxDist = 1` below length `8`), `VoiceSession` /
  `VoiceCapture`, and `SpokenReply` (`SpokenFormatter` plain-text normalization,
  `SpokenChunker` sentence splitting aware of abbreviations such as `a.m.`,
  `p.m.`, `etc.`, and `u.s.`, plus silent offline WAV rendering via
  `AVSpeechSynthesizer.write` with `volume = 1`).
- Personal vocabulary extraction (`PersonalVocabularyExtractor` /
  `PersonalVocabularyRefresher`, `#if !BANANA_PUBLIC`) indexes Mail `SENT` and
  `INBOX` headers, snippets, and authored `prepared` bodies (skipping
  newsletters, trash, and spam), WhatsApp active non-restricted messages
  (skipping archived, revoked, deleted, view-once, and forwarded items),
  Calendar `PersonalContextStore` contacts and recurring workflows, and active
  `VoiceNotes` offline. Candidates are weighted by authored multiplier (`3x`
  `fromMe`, `2x` calendar/notes, `1x` inbound) × exponential recency (`60`-day
  half-life) × log context diversity, filtered against OS spell-checkers
  (`NSSpellChecker` off-main on macOS; batched main-actor `UITextChecker` on
  iOS), and persisted off-backup to `derived-vocabulary.json` (up to `250`
  terms). Settings → Personal vocabulary displays a collapsible `Learned (...)`
  list for one-tap suppression (`suppressDerivedTerm`).
- Dictation, meeting, voice-note, and podcast paths share the vocabulary stack:
  - `VoiceSession.start(...)` merges `customTerms`, top `120` non-suppressed
    derived entries, `PersonalContextProfile` terms, and caller context hints
    while triggering throttled (`6`-hour) refreshes and prefetching CTC 110M in
    the background if absent offline.
  - `KeyboardDictation`, `AssistantView`, and `NoteComposer` supply live
    draft/conversation/note context via `VoiceVocabulary.extractContextHints`
    (acronyms, technical IDs, and mid-sentence or multi-word proper names from up
    to `2,000` trailing characters).
  - Across iOS, iPadOS, and macOS, `DictationModel` runs Cohere Transcribe 2
    Nano q8 (`cohere_encoder_v3`, `cohere_decoder_cache_external_v4`,
    `cohere_alignment_head`) and feeds final-pass `tokenTimings` to
    `ParakeetVocabularyBooster.shared` (`.cohereDictation`: `cbw = 1.0`,
    `minSimilarity = 0.65`, `itnDefaultConfig`), followed by
    `VoiceVocabulary.correct`. Cohere loads with FluidAudio's default compute
    units (`DictationModelConfiguration.fastPath`, encoder and decoder on the
    Neural Engine). Cohere, CTC 110M and Silero unload after 10 minutes of
    inactivity (`DictationResidency.idleUnload`); offline download failures back off for `600` seconds, and
    removing dictation clears CTC 110M when Parakeet v3 is absent.
  - `VoiceNoteStore` computes `VoiceVocabulary.meetingBoostTerms(eventTitle:attendees:)`
    (prioritizing terms linked to attendee/event `contactKeys`), passes them to
    `TranscriptionService.transcribeParakeet` (`ParakeetVocabularyBooster.shared`
    `.meeting`: `cbw = 1.5, minSimilarity = 0.65` with automatic CTC download
    when non-empty terms are supplied) or Apple `SpeechAnalyzer`
    (`AnalysisContext().contextualStrings[.general]` capped at `90`), and runs
    word-level `VoiceVocabulary.correct(words:terms:)` with timestamp
    preservation.
  - `TranscriptCoordinator` extracts show title, author, episode title, and
    sanitized lead show notes (up to `2,000` characters) alongside manual
    `customTerms` via `VoiceVocabulary.podcastBoostTerms(...)` (excluding private
    derived Mail/WhatsApp contacts) and feeds them to Parakeet (`+ CTC 110M`) or
    Apple `SpeechAnalyzer` (`AnalysisContext().contextualStrings[.general]`
    capped at `90`), followed by `VoiceVocabulary.correct(words:terms:)`.
- Spoken voice mode enables concise plain-prose guidance in Pi runtime routing,
  direct read-only note search (`list_notes`) with multi-keyword token fallback
  for multi-entity queries (`VoiceNote.searchTokens` /
  `matchesAllSearchTokens`), and scoped `read_note` routing from meeting detail
  sheets via `Ask Banana`.

## Verification

- On-device Unit & Model tests (`BananaModelTests`: `PersonalVocabularyExtractorTests`
  (6), `VoiceTests` (8), `VoiceAgentFoundationTests` (4), `NoteRepositoryTests`
  (16)) verify `EXPLAIN QUERY PLAN` search-only queries (zero `SCAN` / `TEMP B-TREE`),
  authored/recency/diversity extraction and Mail/WhatsApp/Notes exclusions,
  17-file manifest pinning, obsolete-bundle sweep on upgrade, CTC booster
  mode thresholds and offline guards, podcast context isolation, phrase/compound
  correction safety, adaptive endpointing, and meeting-intelligence schema gates
  (`34/34` selected tests passed, `0` failures).
- Multi-target compilation (`BananaMacBeta` Debug `arm64`, `BananaAppStore`
  `AppStore` `arm64` simulator confirming `#if !BANANA_PUBLIC` isolation) built
  with `0` errors.
- Custom-vocabulary ASR benchmark ([tools/voice/vocab/run.sh](../../tools/voice/vocab/run.sh),
  further documented in [VOICE-EVALS.md](VOICE-EVALS.md#custom-vocabulary-asr-benchmark))
  comparing Parakeet v3, Cohere Transcribe 2 Nano (+ CTC + Qwen3.5-4B repair),
  and Qwen3-ASR (`0.6B-6bit`) across `V = 25, 100, 250` on positive and
  phonetic-trap negative clips (`3/3` unit tests in `test_vocab_bench.py`).
- End-to-end voice agent tests (`tools/voice/e2e/run.sh`, against `FluidAudio 0.18.7`)
  synthesize spoken WAV prompts, decode them with Parakeet v3, apply
  `VoiceVocabulary`, execute real Pi + tool turns with a mid-turn barge-in abort,
  synthesize spoken WAV replies, and decode the spoken replies back via Parakeet
  v3 (`6/6` passed on both Apple Foundation Models and Qwen3.5 4B,
  `bargeInPassed = true`, `vocabularyCorrected = true`).
- Live Cohere Nano + CTC 110M integration check (`VoiceLiveCheck`, against
  `FluidAudio 0.18.7`) verified real 17-file `585,262,001`-byte `DictationAssets`
  installation & SHA-256 stamping, live `parakeet-ctc-110m-coreml` auto-download +
  `tokenizer.json`, `CoherePipeline.loadModels` with `models.alignment != nil` and
  non-empty `tokenTimings`, and `.cohereDictation` + Parakeet `.meeting`
  rescoring on real synthesized speech (recovering `Noor Haddad`, `KestrelDB`,
  and `TrellisPay` with `0` false positives on phonetic-trap speech).
- Simulator UI tests (`TEST_RUNNER_BANANA_TEST_AUDIO` and
  `TEST_RUNNER_BANANA_REMOVE_TEST_MODEL=1` via `zsh tools/ui-tests.sh phone VoiceUITests`)
  passed `9/10` with `0` failures (`1` skipped:
  `testMultiTurnAudioQueueConversationAndInterrupt` when `BANANA_TEST_AUDIO_QUEUE`
  is unset), exercising full 17-file model download + auto-downloaded CTC 110M,
  relaunch decoding of `"Show my day plan"`, Assistant voice turn, Settings
  vocabulary add/remove with `Noor Haddad`, Note detail `Ask Banana`, and model
  removal. Earlier full-queue UI runs (`TEST_RUNNER_BANANA_TEST_AUDIO_QUEUE`)
  passed `10/10` on both iPhone and iPad.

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

## Silero VAD, chunking, recovery, and closed-loop vocabulary

Implemented on December 14, 2026 across `Banana/Voice/`:

- **Silero VAD (`SmoothedVad.swift`, `VoiceCapture.swift`, `DictationModel.swift`)**:
  `SpeechVadEngine` loads FluidAudio's Silero `VadManager` (`16 kHz`) in the
  background and wraps it in `SmoothedVadState` (`450 ms` prefill, `60 ms`
  onset, `450 ms` offline / `1,650 ms` streaming hangover, `0.5` voice
  probability threshold). The decoded audio keeps a `450 ms` tail after speech
  in both modes; a conversation turn still waits the `1,650 ms` hangover, and
  speech resuming inside it restores the pause. `VoiceCapture` falls back to
  RMS `TurnDetector` if Silero is not yet cached and surfaces a 3-second
  no-audio health warning via `VoiceSession.healthWarning`.
- **Decode before stop (`LiveDictation.swift`)**: `VoiceSession` and
  `SystemDictationController` share one capture loop. Once speech has been
  quiet for the tail, the final decode of the trimmed audio starts and its
  text shows as the live words; Insert, or a conversation's turn end, reuses it
  when no speech followed. Partials decode the captured samples in memory once
  a second while speech continues. Cohere Transcribe has no streaming decoder
  in FluidAudio, so every partial is a full pass over the 35 s window. Each
  dictation logs one `🎙 dictation` line (reused or decoded, stop→text, load,
  recognize, refine) to the diagnostics log.
- **Pause-cut chunking (`SmoothedVad.swift`, `VoiceSession.swift`)**:
  `VadChunkPlanner` (`20 s` target, `30 s` max, `5 s` min, `5 s` lookahead)
  splits long recordings at VAD silence valleys so `VoiceSession` decodes
  completed chunks serially in a background task and joins text with
  `CohereChunkJoiner`.
- **Dictation recovery (`DictationRecoveryStore.swift`)**: failed dictations
  longer than `0.3 s` are persisted with audio and `manifest.json` under backup-excluded
  `Application Support/DictationRecovery/` (up to `10` retained items) with
  one-tap Retry in `VoiceControls`.
- **Closed-loop vocabulary (`VoiceVocabulary.swift`, `DictationCorrectionMonitor.swift`)**:
  `VoiceVocabulary.protectedAddressRanges(in:)` prevents string and word-level
  rewriting inside URLs and email addresses while applying `VocabularyAlias`
  mishearing pairs and `SpokenShortcut` expansions. `DictionaryCorrectionDetector`,
  `InAppDictationCorrectionTracker`, and `SystemDictationCorrectionWatcher`
  watch post-dictation user edits (both in-app and via macOS Accessibility)
  to propose adding new custom terms and aliases.

## macOS system-wide dictation

Gated by `MacVoiceCapabilities.supportsSystemWideDictation` (`#if os(macOS) && !BANANA_PUBLIC`):

- **Hotkeys and Secure Input fallback (`GlobalHotKey.swift`, `MenuBarAgenda.swift`)**:
  `MacGlobalHotKeyController` monitors global hotkeys (`DictationShortcutPreset`:
  Right Option default, Right Command, Option+Space, Control+Space) through
  `DictationHotKeyMachine` (`0.35 s` hold threshold and double-tap hands-free
  window). `MacCarbonHotKeyRegistry` shares a single Carbon hotkey handler
  with `JoinMeetingHotKey` and serves as the fallback when
  `IsSecureEventInputEnabled()` blocks the event tap.
- **Receipt-sequenced lazy pasteboard (`PasteTransaction.swift`)**:
  `MacPasteTransactionController` snapshots prior pasteboard items (under `20 MB`),
  stages a lazy `NSPasteboardTypeOwner` declaring `.string` alongside
  `org.nspasteboard.{Transient,Concealed,AutoGenerated}Type`, captures focused
  AX target boundaries for `DictationBoundarySpacing`, sends Command-V, waits
  on `PasteTransactionState` until `.string` materialization settles or fails
  over to `maxWait`, and restores the prior clipboard unless `changeCount`
  changed externally.
- **Audio ergonomics & HUD (`MacAudioErgonomics.swift`, `MacDictationHUD.swift`, `SystemDictationController.swift`)**:
  `AudioDuckingController` mutes or ducks (`0.12`) active CoreAudio output while
  dictating, `AudioInputSelectionPolicy` avoids forcing low-bandwidth Bluetooth
  HFP mics when wired/built-in mics are available (and warns on built-in mic
  when clamshell lid is closed), and `MacDictationHUD` renders states in a
  non-activating floating `NSPanel`.

## Verification on December 14, 2026

- Unit suite covering the new state machines, chunk planner, URL/email-safe
  vocabulary rewriting, correction detector, pasteboard wait policy, and
  recovery store lives in `BananaTests/VoicePipelineTests.swift`.
- `zsh tools/voice/mac-verify/run.sh` (headless macOS harness linking real
  `FluidAudio`, `DTLNAecCoreML` / `DTLNAec256`, AppKit `NSPasteboard`, CoreAudio,
  and IOKit without GUI windows or synthetic keystrokes):
  - `SILERO_VAD_OK maxProb=1.000 padded=102582 trimmed=73728 reduction=28.1%`
  - `DTLN_AEC_OK attenuationDB=39.55 beforeRMS=0.0608 afterRMS=0.0006 nearOutRMS=0.1836`
  - `LAZY_PASTEBOARD_OK concealmentReceipts=0 textReceipts=1 conflictProtected=true`
  - `SYSTEM_PROBES_OK` verified live `AudioProcessAttributionCollector`,
    `MacAudioDeviceManager`, `ClamshellInspector`, and `IsSecureEventInputEnabled()`
- `zsh tools/voice/e2e/run.sh` passed `6/6` on Apple Foundation Models and `6/6`
  on Qwen3.5 4B (`bargeIn=true`, `vocab=true`).
