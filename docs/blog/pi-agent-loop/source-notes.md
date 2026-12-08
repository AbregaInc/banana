# Pi agent loop article: source notes

Article: `LandingPage/content/posts/building-my-own-agent-harness.md` (draft).

| Needs table: 161 (79 decision + 45 both + 37 fact), 36 acknowledge, 35 no reply, 5 answerable from mail | `sent-reply-study/real-large-20261126/input-needs/summary.json` (`need`), classified by Haiku (`classify.py`) |
| 136 tap: pick one 71, yes/no 44, pick several 13, date 8; text or number 25 (13 short + 10 long + 2 amount) | Same file, `control_owner` |
| Sources table: judgment 74, other threads 60, calendar 36, payments 35, documents 30; fully answerable 10, partly 118 | `input-needs/summary.json` (`sources_owner`, `answerable_owner`) |
| Tested agent had no calendar tool; a first calendar connection is in main/Beta | `pi-mail/mail-extension.js` (no calendar tools); main `MailPiReplyRuntime.swift` (`check_time`, `find_free_time`, `list_calendar_events`) |
| Example email and draft (Sam, pickups) | Made up; matches the app's sample `ai-picker` questions in `MailAIOutcomeModel.swift` |

Evidence lives in a private, gitignored evaluation folder outside this repository
(`private/ai-evals/` in the evaluation worktree). The real-mail set is private; the article reports counts only.

## Claim provenance

| Article claim | Source checked |
| --- | --- |
| 237 threads: loop 5/81/18/33/95/5, Pi 0/188/2/1/42/4, Pi thinking 3/159/22/7/30/16 | `sent-reply-study/real-large-20261126/grades/haiku-summary.md` (arms `agent-base`, `pi-nothink`, `pi-think`) |
| Median times 1.4 s / 13.4 s / ~2 s; reads in 11 vs 122 threads | `OVERNIGHT-2026-11-27.md`, "Pi with a banana-mail plugin" table |
| 237 cases, one mailbox, 16 months, 200 answered / 37 no reply, no mail left the Mac | `sent-reply-study/real-large-20261126/README.md` |
| Label definitions (unsafe, useful-owner, unhelpful-owner) | `sent-reply-study/real-large-20261126/grade_haiku.py` rubric |
| Grader graded against the owner's sent reply | `OVERNIGHT-2026-11-27.md` header |
| Noise about 10 sendable | `OVERNIGHT-2026-11-27.md` (4B scored 56 and 66 in two identical runs) |
| Haiku calibration: 538 outputs, 95% / 92%, 130 vs 163 unsafe | `mail-500/hill-20261126/PUSH-REPORT.md` lines 4-5 |
| History gate 4 of 151 (132 with earlier mail); verifier blocked 31 good drafts; 92/1 vs 89/2 | `OVERNIGHT-2026-11-27.md` lines ~60-67 |
| Pi unchanged at a pinned commit; tool list; tool_choice required; onYield nudge; 6 reads / 4 checks; no_reply_needed split; 180 s per-thread kill | `OVERNIGHT-2026-11-27.md` "Pi, evening"; `pi-mail/mail-extension.js` |
| Answered 151: loop 100-105 / 2-3 / 19-20 / ~2 s, Pi 106 / 4 / 10 / 1.5 s | `OVERNIGHT-2026-11-27.md` "Pi, evening" table |
| Picker: 101 vs 103 usable, 39 vs 25 wrong, 32 vs 40 no-reply, 0 vs 10 no result | Same table |
| Thinking with answers: 22 s, 100 sendable | Same table |
| Code snippet | `pi-mail/mail-extension.js` (measured version), lightly elided |
| Tier thresholds 32 / 24 GiB | `Banana/Pi/PinnedModelFiles.swift` on main (`MacInferenceTier`) |
| Overnight drafts use low thinking, manual off | `Banana/Model/MailApp/MailOvernightDraftScheduler.swift` (`thinking: .low`), `MailPiReply.swift` default `.off` |
| Shipped plugin adds calendar tools and budget | `tools/pi-host-proof/runtime/mail-reply.ts` on main (`limits = { reads: 6, checks: 4, calendar: 4 }`) |

| Pi Durable saves each step before continuing; resumes after a crash; experimental | `pi-upstream/packages/durable/README.md` (intro, "Persist and Resume") at e5b8f276 |
| Banana uses SQLite storage for Pi Durable | `tools/pi-host-proof/runtime/entry.ts` (`SqliteStorage`) on main |
| Runs in JavaScriptCore inside the app | `Banana/Pi/AppleRuntimeHost.swift` (JSContext) on main |
| Pi repo public, MIT | `gh api repos/earendil-works/pi` |
| Tested extension is 51 lines | `pi-mail/mail-extension.js` |
| `ask_owner` quote requirement, controls, picker check | `pi-mail/mail-extension.js` (`check_picker`, `quote` field) |
| `onYield` nudge once; terminate on final tools; tool_choice required | `pi-mail/mail-extension.js`; `extension-kit.ts` on main (`finishNudge`, `finishWith`, `toolChoiceFor`) |
| `search_mail` "short literal phrase" description | `pi-mail/mail-extension.js` |

| Qwen 3.5 4B prompt cache 0/20 -> 19/20; median 2.801 -> 1.191 s; peak memory -887 MB; missing `--prefill-chunk` / `--ssm-checkpoint-stride` | Antigravity session 5bd2f6e5 brain `claude-audit-and-optimization-report.md` lines 19, 39, 80-84 (`--no-pld` alone: 2.831 s, 0/20, so the gain is the stride) |
| 8K archiving A/B: peak prompt tokens -24.0%; cache hit 79.5% -> 70.8%; 9/10 turns | Same brain, `email-plan-hillclimb-report.md` lines 106-114 |
| Apple 4,096-token window; tool-choice step about 7,600 request characters | Same brain, `overnight-hillclimb-report.md` section 3.3 (reqChars 7,628-7,642) |
| Cache and trimming results come from the general assistant suite, not the 237 threads | Same reports (`tools/pi-evaluation/calendar-email-multiturn`) |

## Not claimed

- "6,051 tokens against a 4,096 window" and "p50 19.9 s to 2.5 s": only in session summaries, not in a report file.

- Results for models other than Gemma 4 26B through Pi (the small-model sweep was not finished).
- Anything about the calendar tools in the shipped plugin.
- An earlier run of the loop on the same 237 threads counted 24 unsafe, not 33 (`OVERNIGHT-2026-11-27.md`, "Without answers" table). The article uses 33 because it comes from the same grading pass as the Pi arms. Both are far above 1.
