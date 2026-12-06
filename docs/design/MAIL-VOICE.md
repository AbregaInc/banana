# Personal Mail Voice (On-Device)

December 2026. Writes email drafts in the owner's own voice locally, with zero cross-user data sharing.

## Why Track 1 runs strictly on-device

- **Google API Services User Data Policy (Limited Use):** Gmail and Google Calendar data cannot leave the user's personalized experience to train generalized models or enrich shared datasets. Every voice signal, exemplar, and future local adapter stays solely on the owner's devices for that owner's own drafts.
- **No "AI-casual" prompt collapse:** Generic instructions to "sound human" or "sound casual" push models into cliché openers (*"Hope this finds you well"*), length inflation, inbound-message recapping, and unnatural casing. Matching real personal statistics and real Sent exemplars avoids that distortion.

## Track 1 Architecture (Zero Training)

1. **Indexed Local Sent Reader (`Banana/Model/Mail/MailVoiceReader.swift`):**
   - Queries `MailStores.index` (`account` → `label` `'SENT'` → `message_label_by_label` → `message` where `vis = 0`, `fetch_state = 2`, and `fromMe` is set) using covering/primary indexes without table scans or temp B-trees.
   - Prioritizes up to 24 newest prepared Sent bodies matching the active recipient, same non-public organization domain, or recent general Sent mail.
   - Extracts only the owner's authored blocks from `MailPreparedBody` (excluding `.quote` and `.fineprint`).

2. **Recipient-Conditioned Voice Card (`Banana/Model/Mail/MailVoiceProfile.swift`):**
   - Filters out forwarded blocks, out-of-office / auto-replies, URL-only messages, and duplicates.
   - Partitions clean samples across three registers: `.directRecipient` (24-month / 730-day lookback), `.sameDomain` excluding consumer webmail domains (18-month / 548-day lookback), and `.external` (18-month / 548-day lookback).
   - Computes deterministic metrics weighted by an exponential recency decay (180-day half-life): median & p75 word counts, sentence burstiness, greeting rate & top greetings, lowercase-start rate, contraction rate, em-dash usage, bullet-list rate, and per-cliché frequencies.
   - Applies **Personal Cliché Contrast**: only clichés and markers (`em_dash`, specific polite filler) observed in `< 5%` of the owner's own mail are placed in `avoidedAICliches`, so genuine personal habits are preserved.
   - Formats a bounded style-only guidance block (`compact` 650-char mode for Apple Foundation Models; 1400-char mode for Mac local models) containing up to 3 verbatim style exemplars.

3. **Deterministic Email Voice Gate (`Banana/Model/Mail/MailVoiceGate.swift`):**
   - Hard gates (`passedHardChecks`): empty body, bracketed template placeholders (`[Insert Date]`), assistant meta-preambles (`Here's a draft reply:`), and 3-gram word-salad repetition collapse.
   - Soft scoring (`0.0...1.0`): personalized cliché penalties, length inflation against the owner's p75 + inbound length, first-sentence inbound recap detection, and formal greeting mismatches.
   - Emits concise `retryHint` feedback on soft violations.

4. **Strict Grounding Isolation (`Banana/Views/Mail/MailDraftAssistant.swift` & `Banana/Views/Mail/MailPiReply.swift`):**
   - `suppliedText` and `authorInstruction` passed into `MailDraftPrompt.checkGroundingDetailed` never include voice guidance or Sent exemplars. Facts, dates, quantities, and links inside style exemplars can never silently authorize ungrounded claims in a new reply.
   - In the iOS/macOS < 27 fallback path (`MailDraftWorkflow.write`), voice guidance is appended only to system `instructions`, leaving `Your task:` untouched so `isGeneralReply` and `sourceNeeds` behave identically.

5. **Overnight Best-of-N Reranking (`Banana/Model/Mail/MailVoiceCandidateSelector.swift` & `Banana/Model/MailApp/MailOvernightDraftScheduler.swift`):**
   - Evaluates attempt 0 with `MailVoiceGate.evaluate`. Clean drafts (`passedHardChecks && score >= 0.92 && violations.isEmpty`) return immediately with zero extra inference.
   - Drafts with soft tells retry up to 3 attempts total using `MailVoiceGate.retryHint`, returning the highest-scoring grounded draft (and preserving attempt 0 if a retry errors or gets interrupted).

## Example (Noor Haddad, `noor@plan.example`)

- When replying to a colleague at `plan.example`, `MailVoiceReader` selects Noor's `.sameDomain` Sent messages (median 18 words, zero greeting, contractions used, `0%` *"hope this finds you well"*).
- If attempt 0 returns *"Hope this finds you well! Regarding your question about Thursday, I'd be happy to help — yes, 2pm works."*, `MailVoiceGate` scores it down for `hope_this_finds_you_well`, `inbound_recap`, `happy_to_help`, and `em_dash`, generating a retry nudge so attempt 1 converges on *"2pm Thursday works for me."*

## Phase 2 Local Retraining & On-Policy Draft KTO (`Banana/Model/Mail/MailVoiceFeedbackLedger.swift` & `tools/mail-voice/`)

Track 2 trains a strictly local, per-account rank-16 MLX LoRA adapter (~20 MB) on Mac without uploading email text or mixing user data:

1. **On-Policy Draft Outcome Ledger (`MailVoiceFeedbackLedger.swift`):**
   - Stores local-only per-account JSONL draft outcomes (`isExcludedFromBackup = true`, 18-month / 548-day TTL, immediate `purge(account:)` on disconnect).
   - Classifies Sent drafts against Banana's generated draft (`normalizedEditRatio` over word tokens):
     - `+1` desirable KTO: `.sentUnchanged`, `.sentLightlyEdited` (`< 0.15`), `.sentModeratelyEdited` (`finalSentBody` weighted `0.75`), and `finalSentBody` after `.sentHeavilyRewritten` (`> 0.40`).
     - `-1` undesirable KTO: generated draft after `.sentHeavilyRewritten`, `.regenerated`, and `.gateRejected` candidates from Best-of-N selection.
     - Excluded from Voice KTO: `.sentFactOnlyEdit` (masks URLs, emails, times, dates, and numbers; excluded when `>= 85%` of the remaining non-fact wording is unchanged) and `.deletedWithoutReply` (triage signal, not a voice label).
   - **Retrain Trigger Policy (`MailVoiceRetrainPolicy`):** Triggered only when `cleanSentCount >= 150`, respecting a 14-day cooldown unless the active base model changes, and requiring at least 30 new clean Sent messages or 15 new KTO outcomes since the previous adapter build.

2. **Two-Stage MLX SFT → Cached-Ref-Logprob KTO (`tools/mail-voice/train_voice_lora.py`):**
   - **Stage 1 (Recency-Weighted Masked LoRA SFT):** Trains top-8 layers (`rank=16`, `scale=2.0`) on `(inbound + sparse spark) -> Sent` pairs with completion-only loss masking and recency weights.
   - **Stage 2 (Cached Reference Log-Probs):** Computes scalar reference sequence log-probs across the KTO dataset in one no-grad pass under the Stage-1 LoRA so Apple Silicon unified memory never holds base + reference weights concurrently.
   - **Stage 3 (1-Epoch On-Policy KTO):** Updates the Stage-1 LoRA using accumulated effective batch `z_0 = max(0, mean(cur_logp - ref_logp))` and optional NLL SFT anchoring + `pi-mail.js`-style tool-call JSON replay.

3. **Runtime Findings on Apple Silicon (`Qwen3.5-4B-4bit` & `mlx-serve 26.11.4`):**
   - **`mlx-serve 26.11.4` has no dynamic LoRA flag:** Serving a personalized LoRA on Mac requires either `mlx_lm fuse` (creates a fused 4-bit model copy) or routing Mail Voice drafting through a bundled `PiRuntime` worker (`mlx_lm.load(model, adapter_path=...)` with zero disk duplication).
   - **MLX 0.32.4 VJP workarounds for `Qwen3.5`:** Keep frozen lower `GatedDeltaNet` layers in `.eval()` (avoids `Primitive::vjp Not implemented for CustomKernel`), enable `.train()` only on adapted top layers, replace uncached attention with a pure-MLX float32 SDPA fallback during backward passes (`head_dim = 256` vector-kernel VJP limitation), and pass `enable_thinking=False` to `apply_chat_template`.
   - **Drop-in `v6` readiness:** Both `train_voice_lora.py` and `eval_voice_lora.py` take any `--model` directory, so `improved-ai` `v6` checkpoints swap in with a single flag.

4. **Measured Baseline Benchmark on Stock `Qwen3.5-4B-4bit` (Synthetic Noor Persona, `rank=16`, `num_layers=8`, Dec 2026):**
   - **Resource & Wall Time:** `8.12M` trainable parameters (`1.22%` of packed 4-bit params), **`7.46 GB`** peak GPU memory, **~3m 39s total** (`84.7s` Stage-1 SFT + `29.2s` cached reference log-prob pass + `105.2s` Stage-3 KTO with tool replay).
   - **Why Tool Replay / Adapter Isolation Matters:** Training KTO purely on email voice drops held-out tool-call JSON validity from `1.000` (`base_zero_shot` / `track1_voice_card`) to `0.833` after SFT and `0.583` after KTO (`tool_exact_name_rate`: `0.583 → 0.417 → 0.167`) and hit one EOS-miss phrase loop (`hard_pass_rate: 0.95`, caught by `MailVoiceGate.hasWordSaladLoop`). Mixing 12 synthetic tool-replay examples into Stage 1 restored **`1.000` JSON validity** (`12/12`), raised exact tool match to **`0.833`** (`10/12`), and brought `hard_pass_rate` to **`1.000`** (`20/20`).
   - **Style & Grounding Comparison (20 held-out synthetic emails, Noor target median 9–10 words, 100% lowercase start, 0% clichés):**
     - `base_zero_shot`: `0.50` clean pass, `0.90` mean gate score, `0.50` inbound recap, `0.00` lowercase start, `13` median words, `0` exemplar leaks, `1.00` tool JSON.
     - `track1_voice_card`: `1.00` clean pass, `1.00` mean gate score, `0.00` recap, `1.00` lowercase start, `6` median words, **`1` exemplar leak** (verbatim copied exemplar line on `eval-02`, lowering expected-fact match to `0.80`), `1.00` tool JSON.
     - `phase2_sft_lora` (+ tool replay): `0.85` clean pass, `0.97` mean gate score, `0.15` recap, `1.00` lowercase start, `7` median words, `0` grounding leaks, `0.90` expected-fact match, `1.00` tool JSON (`0.833` exact).
     - `phase2_sft_kto_lora` (+ tool replay): `0.85` clean pass, `0.97` mean gate score, `0.15` recap, `1.00` lowercase start, `10` median words, `0` grounding leaks, `0.80` expected-fact match, `1.00` tool JSON (`0.833` exact).
