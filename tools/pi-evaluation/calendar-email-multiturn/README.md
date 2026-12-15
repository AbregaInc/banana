# Multi-turn Calendar + Email Evaluation Harness

End-to-end multi-turn evaluation suite for Banana Pi (`pi-agent.js`) and Mail Reply (`pi-mail.js`) covering Calendar read parity, Email read parity (including pagination, mailboxes, labels, attachments, and multi-thread comparison), cross-domain Calendar + Email workflows, prompt-injection safety, and unsupported-action boundaries.

All fixtures and scenarios use fictional **Noor Haddad** (`noor@plan.example` / `noor@studio.example`) data and execute calendar logic against real Swift code compiled from `Banana/Pi/`.

## Modes & Usage

Run against a local Mac MLX model:

```sh
node tools/pi-evaluation/calendar-email-multiturn/run.mjs \
  --model-path "/path/to/model" \
  --port 18440 \
  --mode guardrailed \
  --thinking off \
  --full-app on \
  --scenarios applied-mailbox-and-ai-scenarios.json \
  --out private/ai-evals/applied-ai-mlx
```

Run directly against on-device Apple Foundation Models (matches iPhone/iPad & Mac 4K fallback):

```sh
node tools/pi-evaluation/calendar-email-multiturn/run.mjs \
  --backend apple \
  --mode routed \
  --thinking off \
  --full-app on \
  --scenarios applied-mailbox-and-ai-scenarios.json \
  --out private/ai-evals/applied-ai-apple
```

Options:
- `--backend mlx|apple` — `mlx` runs `mlx-serve` against `--model-path`; `apple` compiles and runs the native `AppleFoundationModel` bridge (`--apple-runner BIN` reuses a prebuilt binary).
- `--mode guardrailed|routed|norouter` — `routed` runs `routeGeneration` from `Banana/Pi/Resources/pi-agent.js`; `guardrailed` runs `guardrailedGeneration`; `norouter` sends all live system instructions and tool schemas directly to the model.
- `--thinking off|budget128|budget256` — `budget256` enables `enable_thinking: true, reasoning_effort: 'low', reasoning_budget_tokens: 256` on synthesis steps (`tools.length === 0` or tool-result synthesis), matching `LocalInferenceTransport.swift`, while keeping tool selection/extraction deterministic (`enable_thinking: false`).
- `--scenarios <file>` — scenario suite (`scenarios.json`, `full-app-scenarios.json`, `email-plan-real-scenarios.json`, `calendar-email-actions-scenarios.json`, `long-horizon-scenarios.json`, `applied-mailbox-and-ai-scenarios.json`).
- `--scenario <id>` — optional comma-separated filter to run specific scenario IDs.
- `--max-rounds <n>` — max tool rounds per user turn (default `8`).

Scoring:
```sh
node tools/pi-evaluation/calendar-email-multiturn/score.mjs \
  private/ai-evals/calendar-email-multiturn-2026-11-29/<run-dir>
```
