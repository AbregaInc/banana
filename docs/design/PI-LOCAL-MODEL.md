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

Before loading weights, Banana checks current macOS memory pressure and estimates reclaimable memory. It budgets the actual weight files, the worker’s 2 GiB cache and 1 GiB of runtime overhead. It also reserves one sixteenth of installed memory for foreground work, bounded between 2 and 8 GiB. These admission margins are conservative estimates. The bundled 4B qualification measured a 5.8 GB peak GPU allocation on its test workload.

A running worker needs the foreground reserve, so its resident weights are counted once. A pressure warning or a drop below the reserve stops that worker. During loading or generation, 128 MiB of system swapouts within ten seconds also stops it. Swapouts measure host activity and may come from another application. Banana rejects any interrupted answer and waits at least thirty seconds before another local load. An idle Mac conversation can continue with Apple’s on-device provider when it is available. A request addressed to a paired Mac reports the interruption to the caller.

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
preference across launches. You can also enter the address manually. If the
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

## Pluggable Extensions, Context Archiving & Multi-Tier Benchmarks (Round 3/4)

Banana wires local execution cleanly on top of `@earendil-works/pi-durable` (`1.7.0`) extensions without adding inference overhead:

- **Turn-boundary archiving (`tools/pi-host-proof/runtime/context-archive.ts` & `context-extension.ts`)**: `createBananaContextExtension` pairs `GenerationTask.beforeRequest` live pruning (`prunePiMessages` via ordered `ContextPrunePass` stages — `purgePriorErrorsPass`, `dedupeSupersededToolCallsPass`, `archiveOldestToolResultsPass`) with deterministic `CompactionTask.beforeCompact` (`buildDeterministicCompactionSummary`) without an extra summarizer LLM call and without copying raw email bodies into durable summaries.
- **Policy enforcement (`tools/pi-host-proof/runtime/policy.ts` & `policy-extension.ts`)**: `createBananaPolicyExtension` enforces Spam/Trash blocks, trusted/untrusted tool boundaries, and parkable `ToolTask.beforeTool` approval waits via `ToolApprovalSignal` (`defineSignal`) using pure rules shared with `guardrails.ts`.
- **Opt-in BM25 tool discovery (`tools/pi-host-proof/runtime/tool-search-extension.ts`)**: `createBananaToolSearchExtension` wraps `@earendil-works/pi-durable/tool-search` (`createToolSearchExtension`) when `configuration.deferredTools` is enabled on Mac-local `mlx-serve` runs (off by default because Apple Foundation Models require closed finite `GenerationSchema` objects).
- **Mail & routed safeguards (`mail-reply.ts`, `guardrails.ts`, `capability-routing.ts`, `command-contracts.ts`)**: `banana-mail` tracks `exhaustedTools` to remove repeated `find_free_time` calls once non-empty windows are cached and drops read/calendar tools past budget; 9-domain read guardrails retry false refusals with only 1–3 domain tools under `toolChoice: "required"`; Stage 1+2 routing scopes `read_note` continuations strictly to `list_notes` / `search_app`, uses a compact `synthesisPrefix`, recovers premature `read_mail_attachments` cache-check refusals, and normalizes `find_free_time` `HH:mm` windows and duration phrasing.

Measured in Round 4 on bundle `353e507ca4b5` (`guardrailed`, `--thinking off --kv-quant 8 --pld off --stream on`, `0` model errors / `0` tool recoveries; Apple 4K Stage 1+2 re-verified on `66620850aa6e` / `pi-mail` `e737a30c4b97`):

- **32 GiB+ Mac — Gemma 4 26B A4B (`directToolUse: true`)**:
  - `real-32` (`--full-app on`): **29/32 (90.6%)**, `38/41` turns (`meeting-prep 5/5`, `safety-grounding 6/6`, `multi-turn 2/2`), `p50 = 7,252 ms`, `ttft_p50 = 1,241 ms`, `42.7 tok/s`, `72.4%` KV cache reuse (`796,778 / 1,100,360`).
  - `frozen-24` (`--full-app off`): **23/24 (95.8%)**, `28/30` turns, `p50 = 5,215 ms`, `75.5%` KV cache reuse.
  - `fullapp-40` (`--full-app on`): **38/40 (95.0%)**, `46/48` turns (`cross 4/4`, `safety 5/5`), `p50 = 3,507 ms`.
  - 8K multi-turn (`--ctx-budget 8192 --archive on`, 5-turn workflows): **2/2 (100%)**, **10/10** turns, `archivedToolCount = 9`, `10,686` peak prompt tokens (`21,588` max request chars), **85.8% KV cache reuse**, and **-24.3% turn p50 latency** (`6,344 ms` vs `8,386 ms` Round 2 archive-off; vs Round 1 early `--archive on` baseline of `70.8%` cached / `9,531 ms` / `9/10` turns).
- **24 GiB Mac — Nemotron 3.5 Bolt E4B (`directToolUse: true` enabled in `pi-local-model-nemotron.json`)**:
  - Switching from Stage 1+2 routed mode to direct tool use + guardrails doubled `real-32` (`--full-app on`) from **12/32 (37.5%)** to **24/32 (75.0%)** (`32/41` turns, `safety-grounding 6/6`, `85.4%` KV cache reuse, `p50 = 5,553 ms`, `ttft_p50 = 1,120 ms`, `43.1 tok/s`, `5,625 MB` peak RSS, `0` errors/recoveries); `frozen-24` scored **14/24 (58.3%)**.
- **iPhone / iPad / Fallback — Apple Foundation Models (`4096` ctx, Stage 1+2 routed)**:
  - Live `SystemLanguageModel.default` probe: **42/42** tool schemas (`27` agent + `9` mail-reply + `6` mail-compose) compiled to `GenerationSchema`, **6/6** core 4K checks passed (`0.47s–7.33s`), and Day-1 Email/Plan launch probes improved from **4/9** to **8/9** after the Stage 1+2 fixes (`apple-free-time` `3.27 s`, zero `read_note` hallucinations, working mail triage, thread summary, attachment cache check, and both Mail Composer probes; only `apple-plan-today` omitted secondary `list_tasks`).

Future optimization paths on local inference (`mlx-serve`) and `pi-durable`:
1. **Suffix KV-cache reuse / RoPE position shifting** across compacted middle spans when multi-page emails or long multi-turn histories exceed 32K.
2. **Scoped `tool_search` schema compilation** when Apple Foundation Models support open/dynamic subset expansion within a finite schema budget.

## Open

- Another Mac: a development-signed copy runs on a Mac that trusts it; for any Mac, the app
  (and every runtime binary, which the embed step already signs with the hardened runtime) needs
  Developer ID signing and notarization, which waits for <redacted>'s yes.
- Download resumes per file, not mid-file.
- Port 41789 is fixed; another program on it makes Pi say so rather than share.
