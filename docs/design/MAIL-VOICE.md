# Personal Mail Voice (On-Device)

December 2026. Writes email drafts in the owner's own voice locally, with zero cross-user or cross-account data sharing.

## Why Track 1 runs strictly on-device

- **Google API Services User Data Policy (Limited Use):** Gmail and Google Calendar data cannot leave the user's personalized experience to train generalized models or enrich shared datasets. Every voice signal, exemplar, and future local adapter stays solely on the owner's devices, isolated per account, for that account's own drafts.
- **No "AI-casual" prompt collapse:** Generic instructions to "sound human" or "sound casual" push models into cliché openers (*"Hope this finds you well"*), length inflation, inbound-message recapping, and unnatural casing. Matching real personal statistics and real Sent exemplars avoids that distortion.

## Track 1 Architecture (Live, Zero Training)

1. **Indexed Local Sent Reader (`Banana/Model/Mail/MailVoiceReader.swift`):**
   - Queries `MailStores.index` (`account` → `label` `'SENT'` → `message_label_by_label` → `message` where `vis = 0`, `fetch_state = 2`, and `fromMe` is set) using covering/primary indexes without table scans or temp B-trees.
   - Prioritizes up to 24 newest prepared Sent bodies matching the active recipient, same non-public organization domain, or recent general Sent mail.
   - Extracts only the owner's authored blocks from `MailPreparedBody` (excluding `.quote` and `.fineprint`).

2. **Recipient-Conditioned Voice Card (`Banana/Model/Mail/MailVoiceProfile.swift`):**
   - Filters out forwarded blocks, out-of-office / auto-replies, URL-only messages, and duplicates.
   - Partitions clean samples across three registers: `.directRecipient` (24-month / 730-day lookback), `.sameDomain` excluding consumer webmail domains (18-month / 548-day lookback), and `.external` (18-month / 548-day lookback).
   - Computes deterministic metrics weighted by an exponential recency decay (180-day half-life): median & p75 word counts, sentence burstiness, greeting rate & top greetings, sign-off rate & top sign-off (`signOffRate`, `topSignOff`), lowercase-start rate, contraction rate, em-dash usage, bullet-list rate, and per-cliché frequencies.
   - Applies **Personal Cliché Contrast**: only clichés and markers (`em_dash`, prioritized first, plus specific polite filler) observed in `< 5%` of the owner's own mail are placed in `avoidedAICliches`, so genuine personal habits are preserved.
   - Formats a bounded style-only guidance block (`compact` 650-char mode for Apple Foundation Models; 1400-char mode for Mac local models) containing greeting/sign-off adherence cues and up to 3 verbatim style exemplars.

3. **Deterministic Email Voice Gate (`Banana/Model/Mail/MailVoiceGate.swift`):**
   - Hard gates (`passedHardChecks`): empty body, bracketed template placeholders (`[Insert Date]`), assistant meta-preambles (`Here's a draft reply:`), leaked email headers, and 3-gram word-salad repetition collapse.
   - Soft scoring (`0.0...1.0`): personalized cliché penalties, length inflation against the owner's p75 + inbound length, first-sentence inbound recap detection, and formal greeting mismatches.
   - Emits concise `retryHint` feedback on soft violations.

4. **Strict Grounding Isolation (`Banana/Views/Mail/MailDraftAssistant.swift`, `MailDraftPrompt.swift`, `MailPiReply.swift`):**
   - `MailDraftPrompt.stripInstructionMetadata` strips `Owner voice` guidance, style adjustments, working draft data, and selected email sections before extracting expectations.
   - `suppliedText` and `authorInstruction` passed into `MailDraftPrompt.checkGroundingDetailed` never include voice guidance or Sent exemplars. Facts, dates, quantities, and links inside style exemplars can never silently authorize ungrounded claims in a new reply.

5. **Overnight Best-of-N Reranking (`Banana/Model/Mail/MailVoiceCandidateSelector.swift` & `Banana/Model/MailApp/MailOvernightPass.swift`):**
   - Evaluates attempt 0 with `MailVoiceGate.evaluate`. Clean drafts (`passedHardChecks && score >= 0.92 && violations.isEmpty`) return immediately with zero extra inference.
   - Drafts with soft tells or hard failures retry up to 3 attempts total using `MailVoiceGate.retryHint`, returning the highest-scoring grounded draft and surfacing rejected candidates via `onRejected`.

6. **Which mail gets an overnight draft (`MailOvernightPass`, `MailOvernightDrafts`, `MailAutomaticReplyEligibility`):**
   - From 10 pm to 6 am the Mac looks at every thread from the previous day whose newest message is from a person and still unanswered, in the inbox or archived. Spam, trash, promotions, social and forum mail, lists and automated senders are left out.
   - The owner must be on the To line; other people may be too, and the draft replies to all of them.
   - An email that fails is tried at most three times a night and never stops the rest of the account.
   - Each account writes one line to `playback.log` per pass that did something, for example `noor@plan.example: drafted 1 · no reply needed 9 · failed 1 · gemma-4-26b-a4b-it-4bit`.

## Example (Noor Haddad, `noor@plan.example`)

- When replying to a colleague at `plan.example`, `MailVoiceReader` selects Noor's `.sameDomain` Sent messages (median 18 words, zero greeting, contractions used, `0%` *"hope this finds you well"*).
- If attempt 0 returns *"Hope this finds you well! Regarding your question about Thursday, I'd be happy to help — yes, 2pm works."*, `MailVoiceGate` scores it down for `hope_this_finds_you_well`, `inbound_recap`, `happy_to_help`, and `em_dash`, generating a retry nudge so attempt 1 converges on *"2pm Thursday works for me."*

## On-Policy Draft Feedback Ledger & Privacy Lifecycle (`MailVoiceFeedbackLedger.swift` & `MailVoiceDataRetention`)

1. **On-Policy Draft Outcome Ledger (`MailVoiceFeedbackStore`):**
   - Stores local-only per-account JSONL draft outcomes under `AppSupport/VoiceFeedback/<accountHex>.jsonl` (`0o700` directory, `0o600` files, `isExcludedFromBackup = true`, 548-day TTL).
   - Live composer sessions (`MailVoiceDraftTracking` across `MailComposerModel`, `MailComposerBox`, `MailSession+Compose`, and `MailApplication`) and overnight reranking (`MailOvernightDraftScheduler`) record real draft outcomes via `MailVoiceFeedbackClassifier`:
     - `+1` desirable KTO: `.sentUnchanged`, `.sentLightlyEdited` (`< 0.15`), `.sentModeratelyEdited` (`finalSentBody` weighted `0.75`), and `finalSentBody` after `.sentHeavilyRewritten` (`> 0.40`).
     - `-1` undesirable KTO: generated draft after `.sentHeavilyRewritten`, `.regenerated`, and `.gateRejected` candidates from Best-of-N selection.
     - Excluded from Voice KTO: `.sentFactOnlyEdit` (masks URLs, emails, times, dates, and numbers; excluded when `>= 85%` of the remaining non-fact wording is unchanged) and `.deletedWithoutReply` (logged as a triage signal, emits zero KTO records).
   - **Retrain Trigger Policy (`MailVoiceRetrainPolicy`):** Evaluates eligibility only when `cleanSentCount >= 150`, respecting a 14-day cooldown unless the active base model changes, and requiring at least 30 new clean Sent messages or 15 new KTO outcomes since the previous adapter build.

2. **24-Hour Deferred Purge & Immediate Deletion (`MailVoiceDataRetention` in `MailVoiceAdapterStore.swift`):**
   - **Account disconnect / Sign-out:** Calling `GoogleCalendarService.disconnect()`, `GoogleCalendarService.disconnect(email:)`, `BananaAccount.googleDisconnected(email:)`, or `BananaAccount.signedOut()` immediately blocks serving any stored adapter for the affected account(s) (`activeSelection` returns `nil`) and schedules permanent deletion `24` hours later (`disconnectGracePeriodMillis`), keeping earlier deadlines so repeated disconnects never extend retention.
   - **Reconnect / Re-add within 24 hours:** Reconnecting via `GoogleCalendarService`, `BananaAccount.refresh()`, `MailApplication`, or `MailVoiceAdapterManager` cancels pending purge only for reconnected accounts (leaving still-disconnected accounts scheduled), avoiding needless re-downloads while immediately sweeping any expired accounts.
   - **Permanent account deletion:** `BananaAccount.deleteAccount()` (HTTP `204`) calls `purgeAllImmediately()` to erase all feedback ledgers and adapter directories on the spot. Startup sweeps (`BananaApp`, `MailVoiceAdapterManager`) and in-process timers enforce expired deadlines cleanly.

## Phase 2 On-Device LoRA (Disabled by Default)

On-device SFT LoRA training is built behind `MailVoiceAdapterStore.sftTrainingEnabled = false` (`MailVoiceAdapterState.enabled = false` by default). Held-out real-mail evaluation (`bench_100`) showed historical-Sent SFT LoRA did not outperform Base Gemma 4 26B + Track 1 (due to entity/faithfulness drift), so overnight training and adapter serving remain off by default while keeping `"Reset Mail Voice…"` visible in settings only when previously trained adapters exist on disk.

1. **Strict Per-Account Isolation (`MailVoiceAdapterStore.swift` & `MailVoiceAdapterManager.swift`):**
   - Adapters are trained and stored strictly per normalized account under `AppSupport/VoiceAdapters/adapters/<accountHex>/<id>` (`0o700` directory, `0o600` `metadata.json`, `isExcludedFromBackup = true`), with `MailVoiceAdapterRecord.account` bound to a single account. Legacy multi-account `metadata.json` records are discarded on decode, and `MailVoiceAdapterManager` builds `ownerDomains` and training datasets per account without merging examples across accounts.

2. **Log & Error Hygiene (`Banana/Pi/Resources/pi-voice-trainer.py` & `MailVoiceAdapterManager.swift`):**
   - `pi-voice-trainer.py` validates/parses JSONL fail-fast before loading model weights, raises symbolic `TrainerError` codes (`emit_safe_error` -> `[error] error_code=...`), sanitizes validation reasons (`sanitize_error_code`), and never prints email text, candidate completions, file contents, or Python tracebacks to stdout, stderr, `validation.json`, or `metrics.json`.
   - `MailVoiceAdapterManager` extracts only validated lowercase `[a-z0-9_.:-]` codes (`<= 80` chars; `MailVoiceAdapterStore.sanitizeErrorCode`) and writes only symbolic codes into `metadata.json`.
   - `tools/check-release.sh` ensures `pi-voice-trainer.py` is stripped from non-AI Apple builds alongside the Pi runtime resources.

3. **Next Phase (On-Policy Draft KTO via `--lora-module`):**
   - Once real local outcomes accumulate in `MailVoiceFeedbackStore`, the next training milestone is testing **on-policy Draft KTO** (reusing KTO scalar math in `tools/mail-voice/kto_math.py`) trained on Base Gemma 4 26B's own drafts vs user edits and mounted per-request via `mlx-serve --lora-module <alias>=<spec>` beside one untouched resident Base Gemma 4 26B rather than global `--lora`.
