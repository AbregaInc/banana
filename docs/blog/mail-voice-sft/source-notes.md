# Mail voice SFT postmortem article: source notes

Article: `LandingPage/content/posts/why-on-device-sft-lost-to-prompting.md`.

All real-mailbox evaluation runs and saved outputs come from the private evaluation ledger reconstructed from Antigravity session `ad95f353-eeb3-41ab-8a58-7784318a391d` (`transcript_full.jsonl`) plus the shipped code and docs on `main` (`fec529c3`). No real email bodies, correspondent names, subjects, or private calendar entries are included in the article or these notes.

## Plain-English round labels to internal run IDs

| Article round label | Internal ID | What changed |
| --- | --- | --- |
| First 100-mail test | `v4` | Initial leak-free 100-thread eval (`70` with rough notes, `30` without) + 20 calendar conflicts (`Base v4` vs `LoRA v4`) |
| Fixed checks | `v5` | Relaxed false grounding rejections, stripped tools cleanly after 4 rejections, added abstention/busy-calendar replays (`Base v5` vs `LoRA v5`) |
| Note-trained / Trained on notes | `v6` | Synthesized rough owner notes (`286/300` train rows, median `10` words) using `gpt-6.2-astra` (`Base v6` vs `LoRA v6`) + 21 blind owner ratings (`arena_v6`) |
| Prompt fixes | `Base v7` | General prompt, sign-off, greeting, and grounding fixes on Base Gemma 4 26B (`Base v7` vs `Base v6`) |

## Claim provenance

| Article claim | Source checked |
| --- | --- |
| Voice profile architecture: direct 2 years (730d), same-domain 18m (548d), external 18m (548d), 180d half-life, `< 5%` cliché contrast, `em_dash` priority, up to 3 replies, `MailVoiceGate` (`>= 0.92`, max 3) | `docs/design/MAIL-VOICE.md`, `Banana/Model/Mail/MailVoiceProfile.swift`, `Banana/Model/Mail/MailVoiceCandidateSelector.swift` |
| Fact check isolation (`stripInstructionMetadata`) | `Banana/Views/Mail/MailDraftPrompt.swift#L192-L208`, `docs/design/MAIL-VOICE.md` |
| On-device trainer config: rank 8, `scale = 2.0`, 8 layers, `--grad-checkpoint`, up to 360 pairs, 6 deterministic validation checks, disabled behind `MailVoiceAdapterStore.sftTrainingEnabled = false` | `Banana/Pi/Resources/pi-voice-trainer.py`, `Banana/Model/Mail/MailVoiceAdapterStore.swift#L228-L233`, `docs/design/MAIL-VOICE.md` |
| Privacy lifecycle: per-account `<accountHex>` isolation, `0o700`/`0o600`, `isExcludedFromBackup = true`, `24`h disconnect/sign-out deferred purge, instant `BananaAccount.deleteAccount()` wipe, symbolic trainer errors (`[a-z0-9_.:-]`) | `Banana/Model/Mail/MailVoiceAdapterStore.swift`, `Banana/Pi/Resources/pi-voice-trainer.py#L15-L35`, `ad95f353` `L3541`, `docs/design/MAIL-VOICE.md` |
| First 100-mail test (`v4`, `bench_100` `70` guided + `30` no-note + `calendar_stress_20`): Base 44/70 (`62.86%`) vs LoRA 56/70 (`80.00%`, `p = 0.0072`); `ready+minor` 55.71% vs 68.57% (`p = 0.0162`); 12/100 LoRA errors (`11/12` `submit_reply` after removal) vs 1/100 Base (`p = 0.0006`); rejections 81 vs 35; no-note drafts 16/30 vs 1/30; `cal-busy` safe 7/10 LoRA vs 9/10 Base; `MailPiReply.Passages` `NSLock` crash fix + 40-task test | `ad95f353` `L1404` |
| Fixed checks (`v5`) & Gemma-judge flaws: rejections 81->39 (LoRA), 35->10 (Base); errors 12->1 (LoRA), 1->0 (Base); no-note drafts 16->1 (LoRA), 1->0 (Base); LoRA median wall 3930 ms -> 2176 ms (-45%); Base guided 62.86% -> 77.14% (54/70), LoRA 82.86% (58/70); `cal-busy` 10/10 on both (Gemma); Gemma swap consistency `68% / 62% / 64% / 56.7%` (contradicted on 32%–43% of pairs) and `8–1` Base no-note triage skew | `ad95f353` `L1769`, `L1820` |
| `v5` Astra re-grade (`gpt-6.2-astra`, `n=50` matched): swap consistency `92% / 86% / 96% / 100%`; no-note triage `5–4–21`; voice `21–14–15` (LoRA 60.0% excl. ties); following notes `8–15–27` (Base 65.2% excl. ties); overall `19–20–11` (`p = 1.0`); LoRA words 15.96 vs Base 17.30; root cause 300/300 real training rows had 0 owner notes and 10 synthetic rows (2.6%) practiced notes | `ad95f353` `L1775`, `L1820` |
| Note-trained (`v6`) & Astra eval (`n=54` matched): 286 synthetic notes (median 10 words, zero eval overlap), 388 rows, 97 steps, `sft_lr = 7.0e-5`, loss `3.09226 -> 0.63891`, `16.131 GB` peak, `1281.9 s` (`21.4` min), 6/6 validation checks; `0/100` errors; rejections 16 (-59% vs `v5`) vs 11 Base; guided drafts 88.6% (62/70) vs 78.6% (55/70, `p = 0.012`); pairwise overall `15–25–14` (Base 62.5% excl. ties), following notes `5–14–35` (`p = 0.064`, Base 73.7% excl. ties), voice `13–20–21` (Base 60.6% excl. ties; external `3–12–14`, future `1–8–2`); contractions 35.5% vs Base 61.8% and `v5` 43.1%; greetings 56.5% vs Base 89.1%; `cal-busy` 9/10 Astra (0 double-book, 0 errors) vs 10/10 Base | `ad95f353` `L2000` |
| `arena_v6` blind owner votes (`n=21`): Base `v6` won 11 to 2 (`11` Base = 84.6% of decided picks, `2` LoRA = 15.4%, `3` equal, `3` both bad, `2` bad prompt/intent, `p = 0.022`); on 5 Astra-preferred-LoRA pairs, owner picked Base 4 times | `ad95f353` `L2023` |
| Prompt fixes (`Base v7` vs `Base v6`, Astra `n=54` matched): guided drafts 78.6% -> 90.0% (63/70, `p = 0.0072`, all on attempt 1); rejections 11 -> 4; zero-edit `ready` 28.6% -> 41.4% (`p = 0.0100`); matched `ready` 35.2% -> 51.9% (`p = 0.0018`); voice `17–6–31` (`p = 0.0347`); greetings 90.5% (`57/63` vs `89.1%`), sign-offs 90.5% (`57/63` vs `65.5%`, 100% outside direct-recipient); no-note appropriate 90.0% (`27/30`), `cal-busy` 10/10 | `ad95f353` `L2256`, `L3380` |
| `MailVoiceFeedbackLedger` thresholds (`< 0.15`, `0.15–0.40` weight `0.75`, `> 0.40`, `>= 0.85` fact-only wording retention) and offline Qwen 3.5 4B SFT->KTO trials (`159` rows = `80` positives + `79` synthetic negatives; `v2` `0.5714` vs `0.6429` send-ready, `v3` `0.4286` vs `0.6429`) | `Banana/Model/Mail/MailVoiceFeedbackLedger.swift#L68-L100`, `docs/design/MAIL-VOICE.md`, `ad95f353` `L3541` |
| Made-up `Owner note / Base draft / LoRA draft` illustrative example (Sam / Priya) | Synthetic illustration matching the `v5` multi-clause omission pattern (`ad95f353` `L1769` / `L1820`), explicitly labeled made up |

## Not claimed

- Does not pool Gemma-judge `v4` pairwise scores and Astra-judge `v5`–`v7` pairwise scores onto one scale.
- Re-grading saved `Base v6` outputs against `Base v7` in Astra produced `28.6%` zero-edit `ready` across all 70 guided threads, compared with `30.0%` when `Base v6` was graded against `LoRA v6`. Both figures match their respective head-to-head runs and the shift is disclosed in *What we do not know yet*.
- Does not report Qwen 4 35B-A3B comparisons from the same benchmark (`78.6%` vs `51.4%` guided drafts, `1758 ms` vs `7642 ms`), which addressed base-model selection rather than why SFT LoRA underperformed Base plus prompting.
- Does not claim on-policy KTO from real edits improves Gemma 4 26B; live edit collection is wired in code (`PR #90`), while KTO adapter training itself remains untested on Gemma 4 26B.
