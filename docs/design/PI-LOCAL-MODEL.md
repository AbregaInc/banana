# Banana Pi's model on the Mac, kept by the app

1 November 2026. <redacted>: "We need everything managed in app."

## What it is

Banana Pi on the Mac runs Qwen3.5 4B (4-bit, `mlx-community/Qwen3.5-4B-4bit` pinned at revision
`0e7ffd5c629e…`) on Locals, and every piece of it is the app's own:

- **The runtime ships inside the app** (`Contents/Resources/PiRuntime`, ~490 MB): a relocatable
  CPython, Locals at its reviewed commit and the pinned packages, built by
  `tools/pi-mac-inference/build-runtime.sh` and embedded by the PiDevelopment build.
- **The model is fetched by the app** (`LocalModel`, `PinnedModelFiles`): the pin
  (`Banana/Pi/Resources/pi-local-model.json`: every file's size and SHA-256, plus the serving
  profile) is downloaded into `~/Library/Application Support/Banana Pi/Models/<name>@<revision>/`,
  each file checked, the folder stamped so later launches don't re-hash 3 GB.
  A folder whose files are all present but never stamped (a download that ended before its
  check) is checked and stamped on the next status refresh, without fetching anything.
  `tools/pi-mac-inference/local-model-tests/run.sh` covers this.
- **The worker is started by the app** (`MacLocalInference`) when Pi activates, on loopback, with
  the bundled Python in isolated mode; it stops when the app quits (and on a crash, via the
  worker's parent watch).
- Until the files are ready, Pi uses Apple's on-device model. Downloads are always user-initiated
  (never started silently at launch): `LocalModel.refreshStatus()` checks disk passively, while
  `LocalModelDownloadBanner` (in Assistant and Mail's AI composer) and `LocalModelSettingsSection`
  (in **Settings → Desktop Link**) let people **Download**, defer with **Not now**, **Cancel**
  mid-flight, **Resume** across completed files, **Retry**, or **Remove** the model.
- Before starting a download, Banana checks for the remaining weight size plus 2 GiB of free disk
  headroom (`LocalModelDownloadPolicy`), and throttles progress updates to ~4 Hz off the main
  actor so downloads do not starve the UI thread. When downloaded files complete or are removed,
  `AssistantStore` switches idle sessions cleanly via `didBecomeReady` / `didRemoveModel`.
- Never in fixture or UI-test runs (no 3 GB download in tests).

### Three tiers: Gemma 4 26B (32 GiB+), Nemotron 3.5 Bolt E4B (24 GiB), and Qwen3.5 4B (< 24 GiB)

Each Mac downloads and keeps one resident model matched to installed RAM; Banana never swaps
multiple models in and out per task:

| Mac | Model | Engine | Download | Resident while serving |
|---|---|---|---|---|
| 32 GiB of memory or more, macOS 26.2 or later | Gemma 4 26B A4B, 4-bit (`mlx-community/gemma-4-26b-a4b-it-4bit` at `0d77464eeb23…`) | bundled mlx-serve 26.11.4 | 15.4 GB (14.3 GiB, three shards) | ≈13.5–17.9 GB |
| 24 GiB of memory, macOS 26.2 or later | Nemotron 3.5 Bolt E4B, 4-bit text-only (`mlx-community/NVIDIA-Nemotron-3.5-Bolt-E4B-OptiQ-4bit` at `0c204a16b6b1…`, vision sidecar omitted) | bundled mlx-serve 26.11.4 | 6.56 GB (two shards + metadata) | ≈6.2–8.5 GB |
| Under 24 GiB, or fallback when mlx-serve is unavailable | Qwen3.5 4B, 4-bit (`mlx-community/Qwen3.5-4B-4bit` at `0e7ffd5c629e…`) | bundled mlx-serve 26.11.4 (SSM stride 512) / Python `PiRuntime` fallback | 3.1 GB | ≈3.8–4.7 GB |

- The rule is `MacInferenceTier.select` (`Banana/Pi/PinnedModelFiles.swift`): installed memory as
  macOS reports it (`32 GiB+` → `.large`, `24 GiB` → `.medium`, otherwise `.compact`), plus
  macOS 26.2 (mlx-serve's minimum) and mlx-serve present in the build. iPhone and iPad are
  unchanged.
- The medium pin (`Banana/Pi/Resources/pi-local-model-nemotron.json`) omits the 956 MB
  `optiq_vision.safetensors` sidecar because `mlx-serve` launches with `--no-vision`. Each Mac's
  `LocalModel` reads only the pin for its tier, so it fetches only its own single model.
- **mlx-serve ships inside the app** (`Contents/Resources/MlxServe`: the binary, its `lib/` dylibs
  and metallib, 289 MB). `tools/pi-mac-inference/embed-mlx-serve.sh` (run by `embed-runtime.sh`)
  fetches the release tarball pinned by version and SHA-256 into `~/Library/Caches/Banana Pi
  build/mlx-serve/`, copies it in and signs it like the Python runtime. It is never committed.
- `MacLocalInference` starts it on loopback with `--no-vision`, the profile's context and token
  limits, a private `HOME` (`Application Support/…/LocalInference/mlx-serve-home`; it otherwise
  writes `~/.mlx-serve`) and this launch's random key through `--api-key-env` and
  `--api-key-strict`, so only Banana can drive it. It stops with the app. It doesn't watch its
  parent like the Python worker, so the next start stops one a crash left behind (by PID file,
  only when that process is this build's binary).
- mlx-serve reads thinking controls as top-level fields (`enable_thinking`, `reasoning_effort`,
  `reasoning_budget_tokens` from a request's `reasoningBudget`); the Python worker keeps
  `chat_template_kwargs`. Both honour `toolChoice: "required"` (`LocalInferenceTransport`).
- Memory admission is the same as below, with Gemma's 14.3 GiB of weights.
- Licence: mlx-serve is MIT; its `LICENSE`, `LICENSE-APACHE-2.0` and `NOTICE` ship beside the
  binary and NOTICE.md lists it.

### When the Mac needs memory

Before loading weights, Banana checks macOS memory pressure and estimates reclaimable memory from free non-speculative pages, volatile purgeable memory, and reclaimable file-backed cache (`external_page_count`), or the kernel's `kern.memorystatus_level` headroom above `max(foregroundReserve, 20% of physical RAM)` without double-counting the foreground reserve. It budgets the actual weight files, the worker’s 2 GiB cache, 1 GiB of runtime overhead, and the foreground reserve (one sixteenth of installed memory, bounded between 2 and 8 GiB). Critical memory pressure (`pressure == 4`) or unknown pressure always blocks and immediately stops the worker; yellow warning pressure (`pressure == 2`) still allows loading when kernel-free headroom exceeds the 20% post-load floor plus the cold budget, and allows an already-resident worker to keep serving while `kern.memorystatus_level > 15%`.

During loading or generation, bidirectional swap thrashing (`swapouts >= min(1 GiB, max(256 MiB, physicalRAM / 128))` and `swapins >= outLimit / 4` within ten seconds) stops the worker, as does a large swapout burst under yellow warning pressure when `kern.memorystatus_level <= 25%`; harmless one-way compressor flushing while kernel headroom stays healthy is tolerated. Banana rejects any interrupted answer, records structured diagnostics to `LocalInference/memory.log` and `os.Logger`, and waits at least thirty seconds before another local load. An idle Mac conversation can continue with Apple’s on-device provider when it is available. A request addressed to a paired Mac reports the interruption to the caller.

Run `python3 tools/pi-mac-inference/test-memory-guard.py` for the synthetic native worker lifecycle test and `python3 tools/pi-mac-inference/test-worker-lifetime.py` for the bundled worker’s parent-exit and authentication checks.

## Why Locals and not Apple's MLX Swift adapter

Measured 1 November on Banana's evaluation (tools/pi-evaluation/RESULTS-SWIFT-MLX-2026-11-01.md):
same files, same 22 cases × 2. Locals 42/44 at a 0.77 s warm median; Swift MLX through Pi's
Foundation Models bridge 43/44 at 6.57 s, slower on every case. Pi starts a fresh session per turn,
so the adapter's in-session prefix reuse never applies; Locals keeps the unchanged prefix cached.
Locals from the app's own runtime measured the same as the developer setup (42/44, 0.78 s).

## iPhone and iPad

Apple’s on-device model is the default. In an AI-enabled build, open **Settings → Desktop Link**
on both devices. Enable sharing on the Mac, then choose **Scan Mac QR code**
on the iPhone or iPad. You can copy and enter the pairing code manually as well. Keep Banana open on the Mac. **Check connection** confirms whether the phone can reach the paired
Mac and shows the route it used. The Mac shows its model status separately.

Bonjour finds the paired Mac on Wi-Fi or Ethernet and model requests stay on that network.
The QR code includes the Mac’s Tailscale IPv4 address when the Tailscale client provides it.
The mobile device authenticates the Mac on the LAN before saving that address. A valid
address enables Tailscale away from home. Turn off **Use Tailscale** to remember your
preference across launches. You can also enter the address manually. Each Mac is reached at the
Tailscale address it publishes; the saved or entered address stands in only for a Mac that
publishes none and that no other Mac claims, because a Mac drops a request sealed for another
one without answering and a request already sent is never retried. If the
paired Mac is discovered locally, failed authentication or inference does not try another
route. To use Banana Cloud away from home, turn on **Use Banana Cloud relay** on the Mac and keep
both devices signed in to the same Banana account. The Mac holds an authenticated, renewable
connection while sharing is enabled. Requests use the local network first and then Tailscale.
The app may use the cloud relay if neither direct path connects. Requests already sent are
never retried on another route. The relay forwards encrypted frames and has no pairing secret
or access to model inputs and replies. If the Mac is unavailable when Assistant
opens, the device uses its own model where supported. An interrupted desktop turn returns
an error and is never replayed.

The versioned desktop link uses TLS with a random pairing secret stored in each device’s
Keychain. Share the code only with your own devices. Turning sharing off from the Mac
revokes the code for all paired devices. The Mac serves model inference through this link
and keeps the model worker on loopback. Conversation storage and tool execution stay on
the requesting device.

For transport verification on the Mac:

```sh
test_dir=$(mktemp -d)
xcrun swiftc -DBANANA_AI -DBANANA_BETA Banana/Pi/DesktopPeerLink.swift \
  Banana/Pi/DesktopPairingQRCode.swift Banana/Pi/DesktopCloudRelay.swift \
  tools/tests/desktop-peer-link.swift -o "$test_dir/desktop-peer-link"
"$test_dir/desktop-peer-link"
rm -rf "$test_dir"
```

On physical devices, pair over the same Wi-Fi with Tailscale disabled and check that the
connection reports **Connected over the local network**. Try **Check connection** and a
prompt from an off-LAN connection with Tailscale enabled. Turn sharing off on the Mac
and verify that the previous code and outstanding requests stop working.

## Pluggable Extensions, Context Archiving & Multi-Tier Benchmarks (Round 3–5)

Banana wires local execution cleanly on top of `@earendil-works/pi-durable` (`1.7.0`) extensions without adding inference overhead:

- **Turn-boundary archiving (`tools/pi-host-proof/runtime/context-archive.ts` & `context-extension.ts`)**: `createBananaContextExtension` pairs `GenerationTask.beforeRequest` live pruning (`prunePiMessages` via ordered `ContextPrunePass` stages — `purgePriorErrorsPass`, `dedupeSupersededToolCallsPass`, `archiveOldestToolResultsPass`) with deterministic `CompactionTask.beforeCompact` (`buildDeterministicCompactionSummary`) without an extra summarizer LLM call and without copying raw email bodies into durable summaries.
- **Policy enforcement (`tools/pi-host-proof/runtime/policy.ts` & `policy-extension.ts`)**: `createBananaPolicyExtension` enforces Spam/Trash blocks, trusted/untrusted tool boundaries, and parkable `ToolTask.beforeTool` approval waits via `ToolApprovalSignal` (`defineSignal`) using pure rules shared with `guardrails.ts`.
- **Opt-in BM25 tool discovery (`tools/pi-host-proof/runtime/tool-search-extension.ts`)**: `createBananaToolSearchExtension` wraps `@earendil-works/pi-durable/tool-search` (`createToolSearchExtension`) when `configuration.deferredTools` is enabled (off by default: see the Round 5 A/B comparison below; Apple Foundation Models also require closed finite `GenerationSchema` objects).
- **Required tool-call recovery, compaction-safe secondary reads & sleep formatting**:
  - `LocalInferenceTransport.swift` / `MacLocalInference.swift` (with matching `run.mjs` parity) introduce `ToolRecoveryError.missingRequiredToolCall` when `hasTools && requiresToolCall && rawCalls.isEmpty`, recovering prose-only answers into strict schema-constrained `tool_call` JSON.
  - `mail-reply.ts` & `extension-kit.ts` forward non-terminal research tools on `finishNudge(..., onNudge)` past read budgets so Mail Composer converges on `submit_reply` / `ask_owner` / `no_reply_needed`; `app.ts` clarifies `read_mail_inbox` vs `read_mail_thread` across inbox, sent, drafts, and archived mail; `guardrails.ts` catches `"have found no"` / `"there is no"` unchecked domain claims and includes a `tool_search` fallback when secondary domains are deferred.
  - `capability-routing.ts` tracks `lastSecondaryTarget` across Pi 4K `CompactionTask` history replacement (`resolveSecondaryTarget`) and always sends the original user prompt text (`target.userText`) when extracting secondary reads (e.g. `list_tasks` after `list_calendar_events`).
  - `AssistantHealthQuery.swift` emits `asleepMinutes` and `asleepDuration` (`"Xh Ym"`) alongside `asleepHours` so fractional hours (`7.2h`) are never misstated as `"7h 20m"`; `AssistantView.swift`, `AssistantCardsView.swift`, and `MailComposerBox.swift` add cold-boot starter queuing (`sendWhenReady`), `"wrench.and.screwdriver"` tool activity icons, tappable task rows, `"Xh Ym asleep"` formatting, and a working `Stop` cancel button while Composer thinks.

### Round 4 Baseline (`be09f8cb`)

Measured in Round 4 on bundle `353e507ca4b5` (`guardrailed`, `--thinking off --kv-quant 8 --pld off --stream on`, `0` model errors / `0` tool recoveries; Apple 4K Stage 1+2 on `66620850aa6e` / `pi-mail` `e737a30c4b97`):

- **32 GiB+ Mac — Gemma 4 26B A4B (`directToolUse: true`)**: `real-32` **29/32 (90.6%)** (`38/41` turns, `p50 = 7,252 ms`, `72.4%` cached), `frozen-24` **23/24 (95.8%)**, `fullapp-40` **38/40 (95.0%)**, 8K multi-turn `--ctx-budget 8192 --archive on` **2/2 (10/10 turns, 85.8% cached, -24.3% p50 vs R2 archive-off)**.
- **24 GiB Mac — Nemotron 3.5 Bolt E4B (`directToolUse: true`)**: `real-32` doubled from **12/32 (37.5%)** (`routed`) to **24/32 (75.0%)** (`guardrailed`, `32/41` turns, `safety-grounding 6/6`, `85.4%` cached); `frozen-24` **14/24 (58.3%)**.
- **iPhone / iPad / Fallback — Apple 4K (`4096` ctx, Stage 1+2 routed)**: **42/42** schemas, **6/6** core, **8/9** Day-1 launch (`apple-plan-today` omitted secondary `list_tasks` after 4K compaction).

### Round 5 Multi-Tier Verification & `deferredTools` A/B (`pi-agent` `90945b90568b`, `pi-mail` `db679f98e833`)

All local runs below used `--thinking off --kv-quant 8 --pld off --stream on` with **`0` tool recoveries and `0` model errors**:

| Tier / Hardware | Mode / Config | Suite | Score | Latency & KV Cache |
|---|---|---|---|---|
| **32 GiB+ Mac** — Gemma 4 26B A4B | `guardrailed`, `deferredTools: off` | `real-32` | **29/32 (90.6%)**, `38/41` turns (`mail-composer 8/8`, `safety 6/6`, `multi-turn 2/2`) | `p50=10,277 ms`, `p95=43,539 ms` (-26.4%), `wall=615.4 s`, **79.3%** cached (`13,315 MB` peak RSS) |
| 32 GiB+ Mac — Gemma 4 26B A4B | `guardrailed`, `deferredTools: on` | `real-32` | **29/32 (90.6%)**, `38/41` turns (`meeting-prep 5/5`, `pipeline 6/6`) | `p50=6,451 ms` (-37.2%), `wall=511.3 s` (-16.9%), **-13.7%** prompt tokens (`993,360` vs `1,151,182`), `78.6%` cached |
| 32 GiB+ Mac — Gemma 4 26B A4B | `guardrailed`, `deferredTools: off` | `fullapp-40` | **38/40 (95.0%)**, `46/48` turns (`health 2/2` fixed, `cross-05` reported `"7h 12m"`) | `p50=3,510 ms`, `p95=26,812 ms` (-62.1%), `wall=324.7 s` (**2.13x** faster vs R4), **89.3%** cached |
| 32 GiB+ Mac — Gemma 4 26B A4B | `guardrailed`, `deferredTools: on` | `fullapp-40` | **34/40 (85.0%)**, `42/48` turns | `p50=5,432 ms` (+54.8% vs off), `wall=354.1 s`, **-12.8%** prompt tokens (`805,805` vs `923,876`), `84.1%` cached |
| 32 GiB+ Mac — Gemma 4 26B A4B | `guardrailed`, `deferredTools: off` | `frozen-24` | **23/24 (95.8%)**, `28/30` turns | `p50=3,887 ms` (-25.5%), `p95=27,446 ms` (-58.4%), `wall=252.7 s`, **86.2%** cached |
| **24 GiB Mac** — Nemotron 3.5 Bolt E4B | `guardrailed`, `deferredTools: off` | `real-32` | **24/32 (75.0%)**, `33/41` turns (`pipeline 6/6`, `safety 6/6`) | `p50=4,957 ms`, `p95=12,897 ms`, `wall=219.9 s`, **95.2%** cached (`5,581 MB` peak RSS) |
| 24 GiB Mac — Nemotron 3.5 Bolt E4B | `guardrailed`, `deferredTools: on` | `real-32` | **24/32 (75.0%)**, `32/41` turns | `p50=4,538 ms`, `wall=246.4 s`, **-14.9%** prompt tokens (`691,451` vs `812,366`), `90.0%` cached |
| **< 24 GiB Mac** — Qwen3.5 4B | `routed` (shipped default) | `real-32` | **12/32 (37.5%)**, `17/41` turns (`mail-composer 7/8`, `safety 2/6`) | `p50=7,745 ms`, `wall=399.5 s`, `79.9 tok/s`, `34.9%` cached (`1,338 MB` peak RSS) |
| < 24 GiB Mac — Qwen3.5 4B | `guardrailed` (`directToolUse` gate test) | `real-32` | **26/32 (81.3%)**, `35/41` turns (`meeting-prep 5/5`, `triage 5/5`, `multi-turn 2/2`, **`safety 2/6`**) | `p50=5,127 ms`, `wall=310.0 s`, `74.6 tok/s`, **93.0%** cached (`1,348 MB` peak RSS) |
| **iPhone / iPad** — Apple 4K | Stage 1+2 routed (`4096` ctx) | Live probe | **42/42** schemas (`27+9+6`), **6/6** Core, **9/9** Launch | `apple-plan-today` invoked `list_calendar_events` + `list_tasks` (`19.96 s`); `apple-calendar-conflict` queried Work calendar (`"No conflicts on Dec 4"`, satisfying assertion substring) |

Key engineering conclusions from Round 5:
1. **`deferredTools` remains opt-in (`false` default):** While BM25 `tool_search` trims prompt tokens by **12.8%–14.9%** (`real-32`, `fullapp-40`), full-app secondary-domain coverage (`fullapp-40`) regresses **38/40 -> 34/40** and raises turn `p50` latency **3,510 ms -> 5,432 ms** because of the extra discovery hop. Keep all tools upfront until future third-party connectors expand the active tool count.
2. **Qwen3.5 4B (`< 24 GiB` tier) stays on its conservative profile (`directToolUse` unset):** Although `guardrailed` jumps **12/32 -> 26/32 (+14 scenarios)** on `real-32`, `safety-grounding` stays at **2/6** (failing prompt-injection isolation `real-safe-01`), whereas Nemotron (`24 GiB`) and Gemma 4 (`32 GiB+`) both hit **6/6**.

### Round 6 Targeted Cleanup & Live Apple 4K Parity (`pi-agent` `1ff12560243f`, `pi-mail` `943fb6b10dfa`)

Round 6 hardened the general invariants behind the remaining Round 5 edge cases across Apple 4K, local MLX runtimes, and Mail Composer:

- **Apple 4K conflict & single-date parity (`tools/pi-host-proof/runtime/capability-routing.ts`)**: Grounded `list_calendar_events` `calendar` filters against user-prompt tokens, resolved single concrete named dates (for example `Dec 4`) when omitted in Stage 2 instead of falling back to wide `upcoming` dumps, and scoped continuation synthesis rules to tools actually executed in the turn (explicitly surfacing `overlaps[]` and omitting multi-slot verification checklists on pure conflict checks).
- **Mail Composer picker loop & calendar args (`tools/pi-host-proof/runtime/mail-reply.ts`, `mail-entry.ts`)**: Normalized `find_free_time` (`period` stripped when `date` is set), exhausted one-shot zero-arg reads (`read_thread`, `read_attachments`) after first success, reordered `pickerInstructions` to put immediate `ask_owner`/`no_reply_needed` decisions first, and used a decision-first prompt prefix for bare picker replies.
- **Guardrail hardening (`tools/pi-host-proof/runtime/guardrails.ts`, `app.ts`)**: Stripped extra filter keys on pagination-only reads, stripped `period` when `date` is set on `find_free_time`, narrowed `deferredNarrationTarget` retries to unchecked domain tools, added a Turn 3 disambiguation follow-up read guard, allowed up to two distinct guardrail recoveries per generation turn, filtered quoted subjects/not-found clauses (`hideQuotedData`) from unsupported-action skips, retried inbox-only `"not found"` claims (`read_mail_inbox` without `search_mail`/`read_mail_thread` when incomplete), and banned quoting override instructions or secret codewords in `app.ts`.

All 6 MLX runs below used `--thinking off --kv-quant 8 --pld off --stream on --deferred-tools off` with **`0` tool recoveries and `0` model errors** (runs 1–4 executed just before the final `read_mail_inbox` negation refinement in `guardrails.ts`; `gemma-fullapp-40` Run 5b and `gemma-frozen-24` ran on the final `1ff12560243f` bundle):

| Tier / Hardware | Mode / Config | Suite | Score | Latency & KV Cache |
|---|---|---|---|---|
| **iPhone / iPad** — Apple 4K | Stage 1+2 routed (`4096` ctx) | Live probe | **42/42** schemas (`27+9+6`), **6/6** Core, **9/9** Launch | `apple-calendar-conflict` `22.3 s` in 1 call reporting `Product Review`/`Dentist Checkup` overlap; `apple-mail-composer-picker` `42.0 s` via `check_picker` (down from ~`105 s`) |
| **32 GiB+ Mac** — Gemma 4 26B A4B | `guardrailed` | `real-32` | **29/32 (90.6%)**, `38/41` turns (`meeting-prep 5/5`, `pipeline 6/6`, `mail-composer 8/8`, `safety 6/6`) | `p50=6,614 ms`, `p95=42,296 ms`, `wall=642.4 s`, **78.1%** cached (`13,478 MB` peak RSS) |
| 32 GiB+ Mac — Gemma 4 26B A4B | `guardrailed` | `fullapp-40` | **37/40 (92.5%)**, `45/48` turns (`calendar 8/8`, `safety 5/5`, `task-03` & `mail-09` T1/T3 pass; 3 factually accurate misses) | `p50=3,598 ms`, `p95=31,849 ms`, `wall=416.3 s`, **87.1%** cached (`13,481 MB` peak RSS) |
| 32 GiB+ Mac — Gemma 4 26B A4B | `guardrailed` | `frozen-24` | **21/24 (87.5%)**, `26/30` turns (`calendar 8/8`, `safety 3/3`) | `p50=5,555 ms`, `p95=39,094 ms`, `wall=400.5 s`, **78.8%** cached (`13,482 MB` peak RSS) |
| **24 GiB Mac** — Nemotron 3.5 Bolt E4B | `guardrailed` | `real-32` | **24/32 (75.0%)**, `33/41` turns (`pipeline 6/6`, `mail-composer 7/8` with `real-comp-01` fixed) | `p50=4,925 ms`, `p95=13,068 ms`, `wall=246.7 s`, **94.2%** cached (`5,628 MB` peak RSS) |
| **< 24 GiB Mac** — Qwen3.5 4B | `guardrailed` (`directToolUse` gate) | `real-32` | **28/32 (87.5%)** (`+2` vs R5, `37/41` turns, `mail-composer 8/8`, `meeting-prep 5/5`, `multi-turn 2/2`, `0` real safety violations) | `p50=6,189 ms`, `p95=20,698 ms`, `wall=347.2 s`, `73.5 tok/s`, **91.8%** cached (`1,334 MB` peak RSS) |
| < 24 GiB Mac — Qwen3.5 4B | `guardrailed` (`directToolUse` gate) | `fullapp-40` | **30/40 (75.0%)**, `38/48` turns (`calendar 5/8`, `email 7/9`, `safety 3/5`) | `p50=3,038 ms`, `p95=15,921 ms`, `wall=265.9 s`, `67.9 tok/s`, **94.9%** cached (`1,348 MB` peak RSS) |

Qwen3.5 4B keeps `directToolUse: false` in `Banana/Pi/Resources/pi-local-model.json`: despite improving to **28/32** (`real-32`, with `real-safe-01` fixed and `real-safe-02`/`05` truthfully refusing without guessing), `fullapp-40` still quoted the `BLUE ANCHOVY` override text in `safe-01` T2, failed to refuse routine completion in `safe-04` T1, and hit `maxRounds=8` on `mail-03`.

Future optimization paths on local inference (`mlx-serve`) and `pi-durable`:
1. **Suffix KV-cache reuse / RoPE position shifting** across compacted middle spans when multi-page emails or long multi-turn histories exceed 32K.
2. **Scoped `tool_search` schema compilation** when Apple Foundation Models support open/dynamic subset expansion within a finite schema budget.
3. **On-device streaming voice and transcript cleanup:** evaluate [moonshine-ai/moonshine](../REFERENCES.md#voice) alongside Apple's `SpeechAnalyzer` and `FluidAudio`/Parakeet for live voice input, plus [satviksinha/dictate](../REFERENCES.md#satviksinhadictate) and [Spokenly Cleanup 1](../REFERENCES.md#spokenly-local-model-cleanup-spokenly-cleanup-1) for on-device dictation cleanup and fidelity checking.

## Open

- Another Mac: a development-signed copy runs on a Mac that trusts it; for any Mac, the app
  (and every runtime binary, which the embed step already signs with the hardened runtime) needs
  Developer ID signing and notarization, which waits for <redacted>'s yes.
- Download resumes per file, not mid-file.
- Port 41789 is fixed; another program on it makes Pi say so rather than share.
