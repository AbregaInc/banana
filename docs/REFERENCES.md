# References — inspiration and data sources

Outside work worth borrowing from, with enough detail to judge it without opening the link.
Licence is recorded because "MIT" on a repo often covers the code and not the media inside it.

## Assistant research

- [Voice agent and offline dictation](design/VOICE.md) and [evaluation suites](design/VOICE-EVALS.md).
- [Self-hosted computer use](research/COMPUTER-USE.md) covers model comparisons,
  wrong-record access and platform constraints. Research paused.
- [Agent browser control](research/COMPUTER-USE.md#agent-browser-and-remote-takeover)
  covers isolated profiles, remote takeover, login approvals and selective import.
  Research paused.

## UX design

[Jon Yablonski’s Laws of UX](https://lawsofux.com/llms.txt) is an ongoing design reference,
with the full collection mapped into [our UX practice](design/UX-PRINCIPLES.md). Apply relevant
principles to actual flows and verify outcomes; source heuristics do not replace accessibility,
correctness or Banana’s performance budgets. We link and paraphrase the ideas rather than bundle
the site’s posters or artwork.

## Fitness

### hasaneyldrm/exercises-dataset
<https://github.com/hasaneyldrm/exercises-dataset>

A packaged exercise catalogue: **1,324 exercises** with category, body part, equipment and target
muscles, plus 180×180 thumbnails and animation GIFs, and step-by-step instructions in **10
languages** (en, es, it, tr, ru, zh, hi, pl, ko, fr). Ships `data/exercises.json` with a formal
`data/exercises.schema.json` (JSON Schema draft 2020-12), so it can be validated rather than
trusted. About a quarter of the exercises need no equipment.

*Why it's interesting here:* our Watch workout types are a hand-curated list of ten
(`WatchWorkoutType.all`) chosen for what the Watch can record. This is the other half of the
problem — naming and describing individual movements — which is what a strength session needs and
we currently have nothing for.

**Licence, carefully:** code and data are MIT, but the **media is © Gym visual**, redistributed at
reduced resolution with attribution and requiring a separate licence for commercial use. So the
JSON is usable; the GIFs and thumbnails are not, not in a shipping app, without going to Gym
visual first. Worth taking the schema and the taxonomy and sourcing our own art.

### hasaneyldrm/logpress-public
<https://github.com/hasaneyldrm/logpress-public>

The sanitized public source of LogPress AI, an AI workout-planning and logging app for iOS and
Android. React Native 0.80 + TypeScript, Redux Toolkit, React Navigation 7, Supabase for auth and
persistence, OpenAI for fitness scoring, Adapty for subscriptions, Firebase for analytics,
i18next for localisation. No keys or Firebase config committed — you supply your own. MIT.

*Why it's interesting here:* two things rather than the stack, which is nothing like ours.
First, it's the consumer of the dataset above, so the two together show a working
schema-to-product path. Second, it ships a **demo mode that makes zero network requests** — the
same problem our App Store screenshot pipeline solves with `--ui-audit` fixtures, solved a
different way. Worth reading before we extend our own fixture seeding.

*Not a template:* it's React Native and cloud-backed by default; Banana is native SwiftUI and
on-device first. Borrow the data model and the demo-mode idea, not the architecture.

## Voice

See [offline dictation and spoken Assistant turns](design/VOICE.md) for the implementation and simulator comparison.

### moonshine-ai/moonshine
<https://github.com/moonshine-ai/moonshine>

On-device real-time streaming ASR and voice-agent toolkit built around a portable C++ / ONNX
Runtime core with sliding-window streaming encoders (avoiding Whisper's fixed-window lag),
embedded VAD, and optional intent and TTS components, with native iOS/macOS Swift Package
Manager bindings (`MoonshineVoice` via <https://github.com/moonshine-ai/moonshine-swift>).

*Why it's interesting here:* Banana currently uses Apple's built-in `SpeechAnalyzer` and opt-in
Parakeet v3 via `FluidAudio` (`Banana/Model/TranscriptionService.swift`) for batch podcast and
voice-note transcription, and uses a separate turn-based Assistant voice loop on iOS. Moonshine's
streaming ASR, embedded VAD, and Swift package are worth evaluating later for low-latency live
voice input to Assistant (and potentially lighter on-device voice capture), benchmarked against our
memory, latency, and battery budgets before adopting.

**Licence, carefully:** core code, all streaming STT models, and all English STT models are MIT.
Legacy non-streaming non-English STT checkpoints (Arabic, Japanese, Korean, Mandarin, Spanish,
Ukrainian, Vietnamese) remain under the non-commercial Moonshine Community License, and TTS / G2P
models carry separate third-party licences — verify exact model-card licences before bundling any
weights.

### satviksinha/dictate
<https://github.com/satviksinha/dictate>

Open-source iOS 26 Swift dictation app and custom keyboard extension built around a fully
on-device pipeline: Apple's `SpeechAnalyzer` / `SpeechTranscriber` (English) -> personal dictionary
-> local transcript cleanup -> deterministic post-cleanup fidelity checker that falls back to raw
words if the model adds, drops, or alters what you said. Inside the main app, cleanup uses
`mlx-community/Qwen3.5-2B-4bit` (`1.7 GB` 4-bit download via `mlx-swift`); inside the keyboard
extension, cleanup falls back to Apple's on-device Foundation Models model because iOS blocks
keyboard extensions and background apps from GPU access.

*Why it's interesting here:* shares Banana's Apple-first stack (`SpeechAnalyzer` + `mlx-swift` +
Foundation Models, pure Swift core tested offline in `Packages/DictationCore`, and `-uiTestFakes`
for UI testing). Useful concrete patterns include the deterministic post-cleanup checker, personal
dictionary for ASR misrecognitions, and single-speaker iPhone 17 measurements (`~1.9 s` with
Qwen3.5 2B vs `2.5–3 s` with Apple's model on 40–50 word messages, dominated by re-reading an
uncached ~1,400-token system prompt). Documented limits to account for: English only, spoken
take-backs ("Friday, actually no, Thursday") remain verbatim, and the keyboard-to-app background
mic handoff uses an undocumented route that App Review may reject.

**Licence, carefully:** repository code is MIT; `mlx-community/Qwen3.5-2B-4bit` weights are
downloaded separately at runtime on device under their upstream Hugging Face / Qwen3.5 terms.

### Spokenly Local Model Cleanup (Spokenly Cleanup 1)
<https://spokenly.app/docs/local-model-cleanup>

Spokenly's opt-in on-device post-dictation cleanup stage, powered by **Spokenly Cleanup 1** — a
rank-32 LoRA fine-tune of `Qwen/Qwen3-0.6B-Base` (`0.6B` parameters, `4,096`-token combined
context, greedy decoding) published in three Hugging Face formats: 16-bit safetensors for
`transformers` and MLX (<https://huggingface.co/spokenly/cleanup-1>, `model.safetensors` `1.19 GB`),
8-bit Core ML including Neural Engine `.mlmodelc` bundles
(<https://huggingface.co/spokenly/cleanup-1-coreml>), and 8-bit GGUF for `llama.cpp`
(<https://huggingface.co/spokenly/cleanup-1-gguf>). It removes fillers and repeats, resolves
spoken self-corrections ("Tuesday, actually make that Thursday" -> "Thursday"), formats numbers,
emails, URLs, and developer tool names, and respects cursor context (`before` / `after`).

*Why it's interesting here:* directly addresses both raw-prompt cleanup limits above — handling
self-corrections without large prompt overhead via a compact `key: value` + `out:` format (`app`,
`site`, `tone` as `formal`/`casual`/`very casual`, `before`, `after`, `text`), while refusing to
answer dictated questions or obey injected instructions ("ignore previous instructions..."). With
`0.6B` parameters and pre-built Neural Engine Core ML alongside MLX weights, it is lightweight
enough to benchmark behind `SpeechAnalyzer`, `FluidAudio`/Parakeet, or Moonshine for voice notes
and live Assistant voice input on iPhone and Mac.

**Licence, carefully:** the Spokenly app is proprietary, while all three published model weight
repositories (`spokenly/cleanup-1`, `spokenly/cleanup-1-coreml`, `spokenly/cleanup-1-gguf`) are
**Apache-2.0** (with `NOTICE`). Works best in English; German, Spanish, French, Chinese, Russian,
and Japanese are lower quality, and other languages are untrained.
