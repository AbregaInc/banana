# Multi-turn Calendar + Email Evaluation Harness

End-to-end multi-turn evaluation suite for Banana Pi (`pi-agent.js`) and Mail Reply (`pi-mail.js`) covering Calendar read parity, Email read parity (including pagination, mailboxes, labels, attachments, and multi-thread comparison), cross-domain Calendar + Email workflows, prompt-injection safety, and unsupported-action boundaries.

All fixtures and scenarios use fictional **Noor Haddad** (`noor@plan.example` / `noor@studio.example`) data and execute calendar logic against real Swift code compiled from `Banana/Pi/`.

## Modes & Usage

```sh
node tools/pi-evaluation/calendar-email-multiturn/run.mjs \
  --model-path "/path/to/model" \
  --port 18440 \
  --mode routed \
  --thinking off \
  --out private/ai-evals/calendar-email-multiturn-2026-11-29/gemma-routed-off
```

Options:
- `--mode routed|norouter` — `routed` runs `routeGeneration` from `Banana/Pi/Resources/pi-agent.js`; `norouter` sends all live system instructions and tool schemas directly to the model.
- `--thinking off|budget256` — `budget256` enables `enable_thinking: true, reasoning_effort: 'low', reasoning_budget_tokens: 256` on synthesis steps (`tools.length === 0` or tool-result synthesis), matching `LocalInferenceTransport.swift`, while keeping tool selection/extraction deterministic (`enable_thinking: false`).
- `--scenario <id>` — optional filter to run a single scenario ID.
- `--max-rounds <n>` — max tool rounds per user turn (default `8`).

Scoring:
```sh
node tools/pi-evaluation/calendar-email-multiturn/score.mjs \
  private/ai-evals/calendar-email-multiturn-2026-11-29/<run-dir>
```
