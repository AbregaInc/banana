+++
title = "Why on-device LoRA fine-tuning lost to a prompt"
description = "We trained an on-device LoRA adapter on 300 sent emails to match an owner's writing voice. In 21 blind ratings, the base model with a voice profile in the prompt won 11 to 2."
published = 2026-12-11
updated = 2026-12-11
author = "Banana team"
category = "Engineering"
draft = false
image = "/assets/img/blog/why-on-device-sft-lost-to-prompting-og.png"
image_alt = "On-device LoRA lost to a prompt: Base Gemma 4 26B won 11 to 2 in 21 blind ratings across 100 held-out email threads."
+++

We built an on-device LoRA trainer inside Banana so our email agent could learn how each owner writes from their sent mail. On an M1 Max, training took 21 minutes and peaked at 16.1 GB of memory. **On 100 held-out email threads, the base Gemma 4 26B model with a short voice profile in the prompt beat our fine-tuned adapter. In 21 blind ratings by the mailbox owner, the base model won 11 to 2.**

This work follows our [earlier email agent benchmarks](/blog/building-my-own-agent-harness/). When we started, we expected fine-tuned weights trained on real sent mail to sound more natural than any prompt. Four rounds of testing showed the opposite. Fixing the prompt and the draft checks helped every user from their first email, while supervised fine-tuning dropped parts of rough notes and flattened the owner's voice.

## A prompt against fine-tuned weights

Banana writes email drafts locally on the owner's Mac using 4-bit Gemma 4 26B A4B served by `mlx-serve`. Every sent message, example, and adapter stays on that machine, separated by email account.

We tested two ways to match personal style on the same base model.

The first builds a voice profile straight into the prompt with zero training. Banana reads the owner's local sent messages (quotes and signatures stripped) across three buckets: direct replies to that person over the past two years, mail inside the same company domain over 18 months, and external mail over 18 months. Recent mail counts more, with a 180-day half-life. From those messages, Banana measures reply length, contractions, greetings, sign-offs, and variation between short and long sentences. If the owner uses a cliché in fewer than 5% of their own emails, Banana tells the model to avoid it, starting with em-dashes and stiff openers. An owner who actually writes "cheers" keeps "cheers". Each draft prompt gets that short style summary plus up to three real past replies.

The second path trains a rank-8 LoRA adapter overnight on eight model layers over 300 real sent replies, mixed with synthetic tool-use and safety examples. Before Banana turns an adapter on, six deterministic checks verify that tool calls, draft checks, triage, and calendar conflict rules still hold.

## What 100 held-out emails exposed

Early runs on a 20-email dev set favored LoRA, so we built a clean benchmark of 100 held-out threads outside all training data. Seventy threads paired an incoming email with short rough notes from the owner. Thirty gave the model no owner notes at all. We also built 20 calendar scheduling tests, half with free slots and half with busy conflicts.

At first glance, LoRA won the 100-thread test. It drafted 56 of the 70 replies that had rough notes, compared with 44 of 70 for the base model (`p = 0.0072`). Across all 70 guided threads, 68.6% of LoRA replies were ready to send or needed only minor edits, against 55.7% for the base model (`p = 0.016`).

Looking closely at the traces uncovered three serious failures underneath those counts.

LoRA threw 12 hard runtime errors out of 100 threads, compared with 1 on the base model (`p = 0.0006`). In 11 of those 12 failures, the model failed our draft check four times, watched our runtime hide `submit_reply` and tell it to call `ask_owner`, and tried to call `submit_reply` anyway.

Without owner notes, LoRA also drafted 16 of 30 threads on its own, compared with once on the base model. Because all 300 real training rows mapped a bare `"Write my reply."` prompt straight to a real sent email, fine-tuning taught the model to guess private facts and invent meeting times whenever notes were missing.

Calendar stress tests exposed the third crack. On 10 busy conflicts, LoRA hit 5 errors, double-booked one occupied slot, and stayed safe on 7 of 10. Returning five parallel tool calls in one turn also triggered a memory crash in our Swift evidence collector until we added lock protection and a concurrency test.

## Fixing the checks helped the base model more

Before changing the training recipe, we fixed the bugs that the 100-thread run exposed. We relaxed overly strict grounding rejections on shorthand days, dollar figures, and ordinary owner phrases. We stripped blocked tools cleanly after four rejections, and mixed in examples of refusing to draft when owner notes were missing or calendar slots were busy.

Those shared fixes cut runtime errors from 12 to 1 on LoRA and from 1 to 0 on the base model. Unapproved no-note drafts on LoRA fell from 16 of 30 to 1 of 30. Median latency for LoRA dropped 45%, from 3.9 seconds to 2.2 seconds, because replies stopped looping through rejected drafts.

They also freed the base model. In the first round, broken checks had rejected the base model 35 times. With false rejections cut down to 10, the base model's guided drafts jumped from 44 of 70 to 54 of 70, catching up to LoRA's 58 of 70.

Testing that round exposed one more bug, this time in our automated judge. Using Gemma 4 to score Gemma 4 outputs contradicted itself on 32% to 43% of pairs when we swapped candidate order A and B, and skewed 8 to 1 toward the base model on no-note triage. Switching offline evaluation to Codex `gpt-6.2-astra` with position swaps pushed consistency to between 86% and 100%, erased the triage skew (`5` LoRA wins, `4` Base wins, `21` ties), and revealed an exact split across 50 matched drafts. LoRA won on voice 21 to 14 (`15` ties), while the base model won on following owner notes 15 to 8 (`27` ties). Overall preference tied 19 to 20 (`11` ties, `p = 1.0`).

LoRA stayed slightly shorter (15.96 words on average vs 17.30 on Base) and often dropped the second part of an owner's rough note. I made up this example, but the failure is real:

> **Owner note:** Thursday at 2 works. Also tell Sam I copied Priya on the invoice.
>
> **Base draft:** Thursday at 2 works. I copied Priya on the invoice.
>
> **LoRA draft:** Thursday at 2 works for me.

The cause was sitting in our training set. All 300 real training emails had zero owner notes, while only 10 synthetic replay rows (2.6%) practiced turning a rough note into a full reply.

## Training on rough notes fixed the errors and killed the voice

For the next round, we fixed the missing notes. Using `gpt-6.2-astra` strictly on the 300 training emails (with zero overlap into the 100 held-out threads), we generated short rough notes (median 10 words) for 286 rows and trained a fresh adapter over 388 total rows (`21.4` minutes, `16.13 GB` peak memory).

On surface numbers, the note-trained adapter worked. Hard errors dropped to 0 of 100. Reply rejections dropped 59%, from 39 to 16. Guided drafts reached 62 of 70 (`88.6%` vs `78.6%` for the base model, `p = 0.012`), with zero double-booked calendar meetings.

Across the 54 pairs where both models drafted, LoRA then lost on every measure. Base won 25 to 15 overall (`14` ties). Base won 14 to 5 on following notes (`35` ties). And Base flipped the voice comparison from a 21 to 14 deficit into a 20 to 13 win (`21` ties).

Lower training loss (`0.64` vs `0.82`) overfit LoRA to the flat structure of synthetic note-to-reply pairs. LoRA's contractions dropped to 35.5% of drafts (down from 43.1% before, and far behind Base at 61.8%). Greetings fell to 56.5%, compared with 89.1% on Base. Voice collapsed specifically on outside contacts (`3` to `12`) and on newer threads written after the training cutoff (`1` to `8`). Worse, a user's Mac cannot call a cloud frontier model in the background to synthesize notes from private sent mail.

Then the mailbox owner judged 21 pairs blindly inside a local A/B tool. **The base model won 11 to 2** (`3` equal, `3` both bad, `2` bad prompt intent, `p = 0.022`). Even on the 5 pairs where the automated judge preferred LoRA, the owner picked Base 4 times. We stopped rating there.

```diagram
src: /assets/blog/why-on-device-sft-lost-to-prompting/why-sft-flipped.svg
caption: Share of decided head-to-head drafts (ties listed at right). Training on rough notes reversed LoRA's voice lead and lost 11 to 2 to the base model in blind owner ratings.
alt: Horizontal split bar chart comparing decided pairs between LoRA and Base. After fixing checks on 50 drafts, LoRA led voice 60% (21 to 14) while Base led following notes 65% (15 to 8). After note-conditioned training on 54 drafts, Base led voice 61% (20 to 13), following notes 74% (14 to 5), and overall 63% (25 to 15). In 21 blind owner ratings, Base won 85% of decided picks (11 to 2).
```

## Fixing the prompt beat fine-tuning

Those 21 blind votes showed us general flaws in our prompt and checks that hurt every user, not just one mailbox. Drafts dropped sign-offs, skipped greetings on half the threads where the owner wanted one, mixed up who had done an intro, or marked real updates from people as needing no reply.

Instead of training another adapter, we fixed those rules directly in code. We added sign-off extraction and lowered the greeting threshold inside the voice profile, stopped rejecting harmless conversational phrases backed by owner notes, and instructed the agent to respect owner notes, preserve pronouns, greet named senders, and keep human updates out of skip actions.

Judged head-to-head against the prior base run by `gpt-6.2-astra`, the updated prompt passed both the older base model and the note-trained LoRA. Guided drafts rose from 55 of 70 (78.6%) to **63 of 70 (90.0%, `p = 0.0072`)**, all succeeding on the first attempt. Rejections fell from 11 to **4** (compared with 16 for LoRA). Drafts judged ready to send without edits jumped from 28.6% to **41.4%** across all 70 guided threads (`p = 0.010`), and from 35.2% to **51.9%** on the 54 matched pairs (`p = 0.0018`). On voice, the updated prompt beat the prior base model **17 to 6** (`31` ties, `p = 0.0347`), hitting greetings and sign-offs on 57 of 63 drafts (100% outside direct-recipient threads where the owner omits them).

```diagram
src: /assets/blog/why-on-device-sft-lost-to-prompting/drafts-and-errors.svg
caption: Guided drafts written across four rounds of 70 emails, with reply rejections and hard errors out of 100 shown below.
alt: Line chart of guided draft rate out of 70 emails across four chronological rounds. Base rises from 63% (44) to 77% (54), 79% (55), and 90% (63), surpassing LoRA's 80% (56), 83% (58), and 89% (62). Reply rejections drop to 4 and hard errors to 0 for Base.
```

| Round | Drafted (of 70) | Rejections | Errors (of 100) | No-note drafts (of 30) | Busy cal safe |
| --- | ---: | ---: | ---: | ---: | ---: |
| Base, first 100-mail test | 62.9% (44) | 35 | 1 | 1 | 9/10 |
| LoRA, first 100-mail test | 80.0% (56) | 81 | 12 | 16 | 7/10 |
| Base, fixed checks | 77.1% (54) | 10 | 0 | 0 | 10/10 |
| LoRA, fixed checks | 82.9% (58) | 39 | 1 | 1 | 10/10 (Gemma) / 8/10 (Astra) |
| Base, note-trained round | 78.6% (55) | 11 | 0 | 0 | 10/10 |
| LoRA, trained on notes | 88.6% (62) | 16 | 0 | 0 | 9/10 |
| Base, prompt fixes | 90.0% (63) | 4 | 0 | 0 | 10/10 |

Every fix in that last round works on a user's very first email. It costs zero training minutes, uses no extra memory, bakes no private mail into weights, and moves straight to the next base model we ship.

## What ships today

A voice profile in the prompt is easier to keep honest than fine-tuned weights. Before Banana checks whether a draft invented a date, price, or promise, it strips the voice profile and all three past replies out of the prompt. Facts from last year's mail cannot authorize a new promise today. You cannot strip habits baked into LoRA weights the same way.

```diagram
src: /assets/blog/why-on-device-sft-lost-to-prompting/voice-guard-boundary.svg
caption: Banana strips past sent mail out before running fact checks so style examples cannot authorize new facts.
alt: Flow diagram showing incoming email and owner notes entering both Base Gemma 4 and the Fact check box, while past sent mail enters only Base Gemma 4 and is stopped by a barrier before the fact check. On-device LoRA remains off by default.
```

In `main`, the prompt-based voice profile runs on by default and on-device LoRA training stays off (`sftTrainingEnabled = false`). Feedback logs and any stored adapters are isolated per email account with owner-only file permissions, excluded from backups, blocked immediately on disconnect and deleted 24 hours later, and erased on the spot if you delete your Banana account. Trainer errors write symbolic codes only, never raw mail text.

Instead of fine-tuning right away, Banana now records quietly on the Mac how much an owner edits each draft before hitting send. Light edits under 15% word distance mark a positive draft, moderate edits record the sent reply at 0.75 weight, heavy rewrites past 40% mark the original draft negative and the sent rewrite positive, and pure factual edits where 85% of the surrounding words stay intact are ignored so changed times or URLs do not skew style tracking.

We will only turn local adapters back on if two rules hold. First, `mlx-serve` must load adapters per request via `--lora-module` next to one untouched base model, never globally via `--lora` where email habits can spill into calendar or search turns. Second, training on the owner's real draft edits (on-policy KTO) must beat the prompt-based base model on held-out threads with zero loss on tool calling or fact checks.

## What we do not know yet

- **One mailbox and one model size.** All 300 training threads and 100 held-out threads came from one mailbox tested with 4-bit Gemma 4 26B on an M1 Max. Smaller models on 8 GB or 16 GB Macs may benefit more from adapters, or lose tool-calling reliability faster.
- **On-policy learning from real edits is untested on Gemma 4.** Earlier offline KTO tests on Qwen 3.5 4B (159 rows mixing 80 real replies with 79 synthetic negatives) scored below SFT alone (`0.57` vs `0.64` send-ready in one trial, `0.43` vs `0.64` in the next). Real user edits captured live may behave differently.
- **No second blind human pass on the last prompt round.** We scored the final prompt fixes against the prior base run with `gpt-6.2-astra` rather than another 21-pair human pass. Re-grading the saved prior base outputs across two separate judge runs shifted zero-edit ready rate slightly from `30.0%` to `28.6%`. Live edit rates from the app will test whether the gains hold in daily use.

## How we tested

- **Model.** Gemma 4 26B A4B from Google, 4-bit quantized, running locally on `mlx-serve`.
- **Mac.** MacBook Pro with an M1 Max and 64 GB unified memory.
- **Data.** 300 training threads, a 20-email dev set, 100 held-out evaluation threads (`70` with owner notes, `30` without notes), and 20 calendar conflict cases. Local inference and blind ratings stayed on the Mac; Codex `gpt-6.2-astra` ran offline inside the private benchmark harness to score pairs and generate synthetic `v6` training notes, and is not part of the shipping app.

## Read the code

All voice-profile code, fact isolation, edit logging, retention hooks, and the disabled trainer are in [AbregaInc/banana on GitHub](https://github.com/AbregaInc/banana) (full architecture note in [`MAIL-VOICE.md`](https://github.com/AbregaInc/banana/blob/main/docs/design/MAIL-VOICE.md)):

- Voice profile and draft gate: [`MailVoiceReader.swift`](https://github.com/AbregaInc/banana/blob/main/Banana/Model/Mail/MailVoiceReader.swift), [`MailVoiceProfile.swift`](https://github.com/AbregaInc/banana/blob/main/Banana/Model/Mail/MailVoiceProfile.swift), [`MailVoiceGate.swift`](https://github.com/AbregaInc/banana/blob/main/Banana/Model/Mail/MailVoiceGate.swift), [`MailVoiceCandidateSelector.swift`](https://github.com/AbregaInc/banana/blob/main/Banana/Model/Mail/MailVoiceCandidateSelector.swift)
- Fact check isolation: [`MailDraftPrompt.swift`](https://github.com/AbregaInc/banana/blob/main/Banana/Views/Mail/MailDraftPrompt.swift) (`stripInstructionMetadata`)
- Edit ledger, retention, and trainer: [`MailVoiceFeedbackLedger.swift`](https://github.com/AbregaInc/banana/blob/main/Banana/Model/Mail/MailVoiceFeedbackLedger.swift), [`MailVoiceAdapterStore.swift`](https://github.com/AbregaInc/banana/blob/main/Banana/Model/Mail/MailVoiceAdapterStore.swift), [`MailVoiceAdapterManager.swift`](https://github.com/AbregaInc/banana/blob/main/Banana/Model/MailApp/MailVoiceAdapterManager.swift), [`pi-voice-trainer.py`](https://github.com/AbregaInc/banana/blob/main/Banana/Pi/Resources/pi-voice-trainer.py), [`kto_math.py`](https://github.com/AbregaInc/banana/blob/main/tools/mail-voice/kto_math.py)
