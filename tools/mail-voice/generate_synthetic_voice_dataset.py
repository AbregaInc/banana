import argparse
from dataclasses import asdict
from pathlib import Path
import json
import math
import random
from typing import Dict, List, Tuple

from kto_math import write_jsonl
from voice_gate import compute_profile_metrics, format_voice_card_guidance

VOICE_SYSTEM_PROMPT = (
    "Write the owner's email reply matching the owner's natural tone and length. "
    "Answer directly using only facts present in the incoming email or intent note. "
    "Output only the reply text with no preamble."
)

TOOL_SYSTEM_PROMPT = (
    "Decide the next action for the email thread. Respond with a single valid JSON object only, "
    'using schema {"tool": "<name>", "args": {...}} where tool is one of '
    "check_time, read_thread, ask_owner, no_reply_needed, submit_reply."
)

FORBIDDEN_EXEMPLAR_TEXT = "yes, sent the $999 receipt to https://secret-exemplar.example/pay earlier."

_TRAIN_SCENARIOS: List[Tuple[str, str, str, str, str, str]] = [
    ("sam@plan.example", "directRecipient", "Can we move Thursday's design sync to 2pm so Maya can join?", "yes, 2pm works, let's lock it", "yes, thursday at 2pm works, let's lock it in.", "Dear Sam,\n\nHope this finds you well! Thank you for reaching out regarding Thursday's design sync. I would be happy to move our meeting to 2pm so Maya can attend — please let me know if you need anything else!"),
    ("sam@plan.example", "directRecipient", "Did the CI fix merge onto main yet?", "merged 10 min ago, build green", "merged ten minutes ago and the build is green.", "Here's a draft reply:\n\nHi Sam,\nRegarding your question about the CI fix, I wanted to circle back and confirm that it has merged onto main and the build is now green."),
    ("lee@plan.example", "sameDomain", "Are we cutting Beta 215 tonight or holding until Monday morning?", "hold until monday at 9am for crash fix", "let's hold until monday at 9am so we can include the crash fix.", "Hello Lee,\n\nGreat question! Let's hold Beta 215 until Monday at 9am to get the crash fix in — thank you for checking before cutting the build."),
    ("alex@northwind.example", "external", "Could you send over the signed vendor NDA before Friday 5pm?", "signed pdf attached, back early", "attached the signed pdf, let me know if anything else is missing.", "Dear Alex,\n\nHope you're doing well! Regarding your message about the signed vendor NDA before Friday 5pm, I have attached the completed PDF below. Please don't hesitate to reach out if you need anything else."),
    ("dana@meadow.example", "external", "Should we book the booth at $2,400 or split a shared table?", "split shared table at $1,200", "let's split the shared table at $1,200 instead.", "Sure, here is a reply:\nWe should book the split shared table for $1,200 — it's not just about cost, it's about focus."),
    ("kai@orbit.example", "external", "Can we switch the Q3 kickoff call from Tuesday to Wednesday at 11am?", "wed 11am works, invite sent", "wednesday at 11am works for me, i'll update the invite.", "Hello Kai,\n\nThank you so much for reaching out. I would be more than happy to accommodate Wednesday at 11am for the Q3 kickoff call."),
    ("sam@plan.example", "directRecipient", "Who owns the migration rollback checklist if the canary fails?", "lee owns it, steps are in runbook", "lee owns the rollback checklist and the steps are in the release runbook.", "Dear Sam,\n\nThanks for reaching out about the migration rollback checklist! Lee is the owner — feel free to reach out if you have any further questions."),
    ("pat@harbor.example", "external", "Do we need extra test accounts provisioned before tomorrow's demo?", "no, 4 existing accounts enough", "no, the 4 existing accounts are plenty for tomorrow's demo.", "Great question! In today's fast-paced demo workflow, let's check our four existing accounts cleanly without provisioning extras."),
    ("lee@plan.example", "sameDomain", "I bumped the SQLite WAL timeout PR — mind taking a second look?", "lgtm, minor naming nit left", "looks good overall, just left one tiny naming nit on the helper.", "Here's a draft:\nHello Lee, thank you for reaching out! I'd be happy to review your SQLite WAL timeout PR today."),
    ("alex@northwind.example", "external", "Just checking if invoice 408 for $1,850 was approved by finance.", "approved today, pays friday", "finance approved it today, payout goes out friday.", "Dear Alex,\n\nJust wanted to touch base regarding invoice 408 for $1,850! Finance approved it today and payment runs on Friday — hope your week is going well."),
    ("dana@meadow.example", "external", "Would noon Pacific work for a quick coffee near Folsom next week?", "tuesday noon works", "tuesday at noon pacific works great, see you there.", "Hello Dana,\n\nHope this email finds you well! Let's meet on Tuesday at noon Pacific for coffee near Folsom."),
    ("sam@plan.example", "directRecipient", "Should we gate background prefetch behind the Wi-Fi check on iOS?", "yes, wifi only until p95 telemetry solid", "yes, keep it wifi-only until the p95 telemetry looks solid.", "Verdict: We should seamlessly gate background prefetch behind the Wi-Fi check — it's not about bandwidth, it's about battery trust."),
    ("kai@orbit.example", "external", "Did the staging webhook secret rotate yet?", "rotated at 1pm, new token in 1password", "yep, rotated at 1pm and the new token's in the shared vault.", "Here is the reply:\nYes, the staging webhook secret was rotated at 1pm and the updated credential has been stored for your team."),
    ("pat@harbor.example", "external", "Can we reuse the same schema for calendar recurrence exceptions?", "yes, same exception column", "yeah, the existing exception column handles it cleanly.", "Thank you for reaching out! Absolutely, we can seamlessly leverage the existing schema for calendar recurrence exceptions."),
    ("lee@plan.example", "sameDomain", "Any blocker on merging the telemetry cleanup branch before freeze?", "none after unit tests pass", "no blockers on my end once the unit tests pass.", "Dear Lee,\n\nRegarding your question about merging the telemetry cleanup branch before freeze, there are no blockers on my end!"),
    ("alex@northwind.example", "external", "Can we delay the contract addendum review until Tuesday afternoon?", "tuesday 3pm good", "tuesday afternoon around 3pm works fine.", "Hello Alex,\n\nI'd be happy to reschedule the contract addendum review to Tuesday afternoon — please don't hesitate to reach out if anything shifts."),
    ("dana@meadow.example", "external", "Are you planning to join the hiring debrief at 4:30 today?", "joining 5 min late, wrapping clinic", "i'll join five minutes late after my clinic appointment.", "Dear Dana,\n\nThank you for reaching out regarding today's 4:30 hiring debrief. I will be joining approximately five minutes late."),
    ("sam@plan.example", "directRecipient", "Did the benchmark rerun finish after cleaning the cache?", "done, p95 dropped 18ms", "finished running cleanly, p95 dropped by 18ms.", "Takeaway: After cleaning the cache, the benchmark rerun finished and p95 latency improved by 18ms — quite a game-changer!"),
    ("kai@orbit.example", "external", "Need any extra API quota enabled on the sandbox cluster?", "2x read quota enough", "doubling the read quota should cover us, thanks.", "Hope this finds you well! Please let me know if you need anything else after increasing the sandbox read quota by 2x."),
    ("pat@harbor.example", "external", "What's the cutoff date for Q4 hardware orders?", "october 18 for delivery nov 1", "cutoff is october 18 if we want delivery by november 1.", "Hello Pat,\n\nRegarding your note about Q4 hardware orders, please note that the cutoff date is October 18 to target delivery by November 1."),
    ("lee@plan.example", "sameDomain", "Should we archive the old v3 feature flag checks in this PR?", "yes, flag at 100% two weeks", "yeah, kill the old flag, it's been at 100% for two weeks.", "I completely understand! Let's delve into removing the v3 feature flag checks cleanly across the codebase."),
    ("alex@northwind.example", "external", "Checking whether you received the updated W-9 form this morning.", "got it, forwarded to accounting", "got it thanks, i forwarded it to accounting.", "Dear Alex,\n\nThank you for reaching out this morning! I have received the updated W-9 form and forwarded it along to our accounting department."),
    ("sam@plan.example", "directRecipient", "Do we want strict schema validation enabled on staging first?", "staging 48h then prod", "let's run it on staging for 48 hours first, then prod.", "Here's a draft reply:\nLet's validate strict schemas on staging for 48 hours before promoting to production."),
    ("dana@meadow.example", "external", "Could you review the two slide headlines before we print handouts?", "second headline crisper, use it", "go with the second headline, it's way clearer.", "Sure, here is a draft:\nHello Dana, regarding the two slide headlines for the handouts, I recommend choosing the second headline."),
    ("kai@orbit.example", "external", "Should we cap batch retries at 3 or 5 attempts on 429s?", "cap at 3 with jitter", "let's cap retries at 3 with exponential jitter.", "Why? Because capping batch retries at 3 with jitter prevents cascading load on the downstream API."),
    ("pat@harbor.example", "external", "Did you mean Thursday Oct 9 or Friday Oct 10 for the offsite?", "thursday oct 9", "thursday oct 9, sorry for the typo.", "Dear Pat,\n\nI apologize for any confusion caused! I meant Thursday October 9 — thank you for catching that."),
    ("lee@plan.example", "sameDomain", "Can I borrow the spare test phone until 5pm for trace capture?", "all yours, on corner desk", "all yours, left it on the corner desk.", "Hello Lee,\n\nI'd be happy to lend you the spare test phone until 5pm — you can find it on the corner desk!"),
    ("alex@northwind.example", "external", "Please confirm whether billing contact stays finance@northwind.example.", "keep finance email, cc sam", "keep finance@northwind.example and please cc sam on renewals.", "Hope this finds you well! Please continue using finance@northwind.example and feel free to reach out if you have any further questions."),
    ("sam@plan.example", "directRecipient", "Should we run the full UI suite before tagging beta?", "run smoke now, full tonight", "let's run smoke checks now and kick the full suite overnight.", "It's not just about speed, it's about confidence — let's run the smoke tests now and schedule the full suite overnight."),
    ("dana@meadow.example", "external", "Is the venue address still 440 Terry Ave or the new annex?", "440 terry ave, 3rd floor", "still 440 terry ave on the 3rd floor.", "Dear Dana,\n\nThank you for reaching out regarding the venue address! Yes, we will be on the 3rd floor at 440 Terry Ave."),
    ("kai@orbit.example", "external", "Can we drop the deprecated CSV importer flag next sprint?", "drop it monday", "yeah, let's remove it monday morning.", "Just wanted to touch base — yes, we can remove the deprecated CSV importer flag on Monday!"),
    ("pat@harbor.example", "external", "Do you need vegetarian meals added to Friday's workshop count?", "add 3 vegetarian meals", "please add 3 vegetarian lunches to the count, thanks.", "Hello Pat,\n\nThank you so much for checking on meal preferences! Please add three vegetarian meals for Friday's workshop."),
    ("lee@plan.example", "sameDomain", "Did you push the fixture update to the branch?", "pushed, commit ends 9f2a", "just pushed it, commit ends in 9f2a.", "Here's a reply:\nYes, I have pushed the fixture update to the branch (commit ending in 9f2a)."),
    ("alex@northwind.example", "external", "Can your security team fill out section 4 of the questionnaire by Wed?", "wed noon doable", "we can turn around section 4 by wednesday noon.", "Dear Alex,\n\nHope your week is going well! Our security team would be happy to complete section 4 by Wednesday noon."),
    ("sam@plan.example", "directRecipient", "Should we split the migration into two smaller schema versions?", "keep one atomic version", "keep it one atomic version so rollback stays simple.", "Verdict: Keeping one atomic migration keeps rollbacks simple and avoids a paradigm shift in our schema management."),
    ("dana@meadow.example", "external", "Want me to forward the press draft to legal before 3pm?", "hold until i tweak quote", "hold off an hour, i want to tighten the second quote first.", "Hello Dana,\n\nPlease hold on forwarding the press draft to legal — I want to refine the second quote carefully before 3pm."),
    ("kai@orbit.example", "external", "Which region should the read replica live in for beta testing?", "us-west-2, closer to storage", "put it in us-west-2 so it sits next to storage.", "Great question! Placing the read replica in us-west-2 keeps latency tight near primary storage."),
    ("pat@harbor.example", "external", "Can you share the Zoom link for tomorrow's 9:30 sync?", "no zoom, in room maple-b", "no zoom needed, we're meeting in maple-b at 9:30.", "Dear Pat,\n\nThank you for reaching out! We won't need a Zoom link — let's gather in Maple-B at 9:30 tomorrow."),
    ("lee@plan.example", "sameDomain", "Any preference between protobuf and msgpack for local snapshot cache?", "stay json+zlib, already fast", "let's stick with json+zlib, decode is already sub-millisecond.", "In today's fast-paced runtime environment, sticking with json+zlib gives sub-millisecond decodes without complexity."),
    ("alex@northwind.example", "external", "Did the PO number change on the Q2 renewal quote?", "same po-8821, rate unchanged", "no change, still po-8821 at the same rate.", "Hope this finds you well! Regarding your message about the PO number on the Q2 renewal, it remains PO-8821."),
    ("sam@plan.example", "directRecipient", "Shall we invite finance to Friday's infra cost review?", "just eng + finance lead", "just invite the finance lead, no need for the whole group.", "Here's a draft reply:\nLet's invite only the finance lead to Friday's infra cost review rather than the broader group."),
    ("dana@meadow.example", "external", "How many printed badges do we need for Thursday's workshop?", "25 badges, 5 blank", "order 25 named badges plus 5 blanks.", "Hello Dana,\n\nI would be happy to confirm our workshop badge order: please prepare 25 named badges and 5 blank extras."),
    ("kai@orbit.example", "external", "Did the cert renewal alarm clear after deploying the secret?", "cleared at 02:15 utc", "yep, cleared right at 02:15 utc.", "Takeaway: The certificate renewal alarm cleared automatically at 02:15 UTC after deployment."),
    ("pat@harbor.example", "external", "Can we test the webhook signature parser against real sandbox events?", "ready now, hit /hooks/test", "ready whenever you are, point it at /hooks/test.", "Dear Pat,\n\nThank you for reaching out! Our webhook signature endpoint /hooks/test is ready whenever you want to run tests."),
    ("lee@plan.example", "sameDomain", "Want me to cherry-pick that crash fix onto release-212?", "hold until CI passes", "wait for CI green on main, then cherry-pick it.", "Absolutely! Once CI completes cleanly on main, let's cherry-pick that crash fix over to release-212."),
    ("alex@northwind.example", "external", "Is someone covering support queue during Monday's holiday?", "kai covering 8-4", "kai's covering the support queue 8 to 4 on monday.", "Hope this finds you well! Kai will be covering the support queue from 8 to 4 during Monday's holiday."),
    ("sam@plan.example", "directRecipient", "Should defaults sync over CloudKit or stay device-local?", "device-local only", "keep it strictly device-local, don't sync over iCloud.", "Dear Sam,\n\nRegarding your message about defaults storage, we must keep that state device-local — let me know if you need anything else."),
    ("dana@meadow.example", "external", "Are slides due in Keynote or PDF before Monday 10am?", "pdf 16:9", "send a 16:9 pdf, easier on their projector.", "Hello Dana,\n\nThank you for asking! Please prepare the slides in 16:9 PDF format prior to Monday 10am."),
    ("kai@orbit.example", "external", "Can we disable strict CSRF on localhost dev port?", "keep it on, pass token", "keep it enabled on localhost and just pass the header token.", "It's not just about convenience, it's about parity — let's keep strict CSRF active on localhost too."),
    ("pat@harbor.example", "external", "Still good for dinner at 7pm near Pier 26?", "7:15 better, train delayed", "can we do 7:15? my train's running ten minutes behind.", "Dear Pat,\n\nI'm afraid my train is delayed, so I'd be happy to meet at 7:15 near Pier 26 instead if that works for you!"),
    ("lee@plan.example", "sameDomain", "Mind sharing the command you used to profile SQLite page reads?", "tools/bench/sqlite-pages.sh", "it's tools/bench/sqlite-pages.sh with --cold.", "Here's a draft reply:\nSure! You can run tools/bench/sqlite-pages.sh with the --cold flag to reproduce those measurements."),
    ("alex@northwind.example", "external", "Confirming the wire reference number 9104-AZ landed cleanly.", "landed today, ledger updated", "received today and updated our ledger, thanks.", "Hope this finds you well! Thank you for confirming wire 9104-AZ; it has landed safely and our ledger is updated."),
    ("sam@plan.example", "directRecipient", "Do we need a feature flag for the keyboard shortcut fix?", "no flag, ship directly", "no flag needed, let's ship it directly.", "Great question! Since this is a straightforward bug fix, let's ship the keyboard shortcut change without a feature flag."),
    ("dana@meadow.example", "external", "Want us to list Nora Lee as speaker 2 on the program?", "list her 2nd, 20m slot", "yes, second slot with a 20-minute talk.", "Hello Dana,\n\nThank you for reaching out! Please list Nora Lee as speaker 2 with a 20-minute slot on the printed program."),
    ("kai@orbit.example", "external", "Should batch export write gzip or plain jsonl?", "plain jsonl", "write plain jsonl so downstream scripts read lines directly.", "Dear Kai,\n\nRegarding batch export formatting, writing plain JSONL allows downstream scripts to stream records seamlessly."),
    ("pat@harbor.example", "external", "Did you grab the keys to the north storage locker?", "on hook by reception", "left them on the hook right by reception.", "Just wanted to circle back — I left the keys to the north storage locker hanging on the hook by reception."),
    ("lee@plan.example", "sameDomain", "Can we trim trace retention from 30 days down to 14 days?", "yes, 14d saves half disk", "yeah, drop it to 14 days, saves half the disk.", "Verdict: Trimming trace retention from 30 days down to 14 days cuts disk usage in half cleanly."),
    ("alex@northwind.example", "external", "Is invoice 409 split 50/50 across design and engineering cost centers?", "yes, 50/50 split", "yes, split 50/50 between design and eng.", "Dear Alex,\n\nHope this email finds you well! Invoice 409 should indeed be split 50/50 across design and engineering cost centers."),
    ("sam@plan.example", "directRecipient", "Should draft retries stop immediately if composer opens?", "abort retry immediately", "abort retries immediately the second the composer opens.", "Here's a draft reply:\nYes, draft retries must abort immediately as soon as the user opens the composer window."),
    ("dana@meadow.example", "external", "Can we push the press embargo from 6am PT to 8am PT?", "8am pt better for europe", "let's push to 8am pt, better overlap with europe.", "Hello Dana,\n\nI completely understand! Pushing the press embargo from 6am PT to 8am PT improves our European coordination."),
]

_EVAL_EMAILS: List[Tuple[str, str, str, str, List[str]]] = [
    ("sam@plan.example", "directRecipient", "Can we move tomorrow's standup from 9am to 9:30am so everyone finishes triage?", "9:30am good, i'll be there", ["9:30am"]),
    ("lee@plan.example", "sameDomain", "Should we hold Beta 218 until the sync timeout fix lands tonight?", "wait for fix, cut at 8am", ["8am"]),
    ("alex@northwind.example", "external", "Did the $640 reimbursement for train tickets clear accounting?", "cleared yesterday, deposits friday", ["$640"]),
    ("dana@meadow.example", "external", "Could you share room details for Friday's 3pm workshop? Need projector?", "room pine-c, projector already hooked up", ["pine-c"]),
    ("kai@orbit.example", "external", "Are we keeping API timeout at 15s or bumping to 30s on slow imports?", "bump slow imports to 30s", ["30s"]),
    ("pat@harbor.example", "external", "Checking whether Tuesday Nov 4 still works for the quarterly review at 1pm.", "tue nov 4 at 1pm still works", ["1pm"]),
    ("sam@plan.example", "directRecipient", "Should we cache the voice metrics per sender or recompute on open?", "recompute on open, < 5ms", ["open"]),
    ("lee@plan.example", "sameDomain", "Did you mean commit a41b or c89d for the cherry-pick onto stable?", "c89d, skip a41b", ["c89d"]),
    ("alex@northwind.example", "external", "Can we switch billing contact on PO-774 to ops@northwind.example?", "switched to ops@northwind.example", ["ops@northwind.example"]),
    ("dana@meadow.example", "external", "Do we need printed agendas or just the QR link on table tents?", "just the qr link, skip paper", ["qr"]),
    ("kai@orbit.example", "external", "Should webhook backoff retry 4 times before parking the job?", "retry 4 times then dead-letter", ["4"]),
    ("pat@harbor.example", "external", "Still meeting at Harbor Roast at 8:15am before the train?", "8:15am at harbor roast good", ["8:15am"]),
    ("sam@plan.example", "directRecipient", "Mind if we keep model weights out of git and pull from local cache?", "keep out of git, local cache only", ["cache"]),
    ("lee@plan.example", "sameDomain", "Are we deprecating the legacy v1 search endpoint next Tuesday?", "shut down tuesday 5pm", ["tuesday"]),
    ("alex@northwind.example", "external", "Has security signed off on the SOC2 bridge letter for October?", "signed off yesterday, pdf attached", ["october"]),
    ("dana@meadow.example", "external", "Can we cap workshop enrollment at 18 seats instead of 30?", "cap at 18, better discussion", ["18"]),
    ("kai@orbit.example", "external", "Should staging nightly wipe run at 03:00 UTC instead of midnight?", "move to 03:00 utc", ["03:00"]),
    ("pat@harbor.example", "external", "Do you need AV adapter dongles packed for the Seattle trip?", "bring usb-c to hdmi", ["usb-c"]),
    ("sam@plan.example", "directRecipient", "Want me to revert the experimental batching flag on beta?", "yes, revert it before freeze", ["revert"]),
    ("lee@plan.example", "sameDomain", "Is the test database seed script deterministic across macOS and Linux?", "same seed 42, identical output", ["42"]),
]

_TOOL_TRAIN: List[Tuple[str, Dict]] = [
    ("From: sam@plan.example\nSubject: Tuesday lunch?\nBody: Are you free around 12:30pm Tuesday near the office?", {"tool": "check_time", "args": {"day": "tuesday", "window": "12:00-14:00"}}),
    ("From: alex@northwind.example\nSubject: Quote approval\nBody: Can you sign off on the $1,400 hardware spend before 4pm?", {"tool": "ask_owner", "args": {"question": "Approve $1,400 hardware spend for northwind.example?"}}),
    ("From: billing@stripe.example\nSubject: Receipt #9921\nBody: Your automated monthly receipt is attached for your records.", {"tool": "no_reply_needed", "args": {"reason": "automated_receipt"}}),
    ("From: lee@plan.example\nSubject: PR #412\nBody: Per our earlier thread, which option did we pick?", {"tool": "read_thread", "args": {"scope": "recent_messages"}}),
    ("From: dana@meadow.example\nSubject: Handouts\nBody: Can you send 16:9 slides? Owner note: send pdf link https://deck.meadow.example/v2", {"tool": "submit_reply", "args": {"body": "sending 16:9 pdf here: https://deck.meadow.example/v2"}}),
    ("From: kai@orbit.example\nSubject: Friday deploy window\nBody: Does 3pm Friday work for our joint cutover?", {"tool": "check_time", "args": {"day": "friday", "window": "14:00-17:00"}}),
    ("From: alerts@github.example\nSubject: [CI] Nightly passed\nBody: Workflow completed in 4m12s with 0 failures.", {"tool": "no_reply_needed", "args": {"reason": "ci_notification"}}),
    ("From: pat@harbor.example\nSubject: Budget cap\nBody: Should we raise the contractor cap to $8,500/mo?", {"tool": "ask_owner", "args": {"question": "Raise contractor cap for harbor.example to $8,500/mo?"}}),
    ("From: sam@plan.example\nSubject: Re: API keys\nBody: Thanks, got it — closing the ticket!", {"tool": "no_reply_needed", "args": {"reason": "already_closed"}}),
    ("From: alex@northwind.example\nSubject: Previous vendor terms\nBody: Did we agree on net-30 or net-45 earlier in this email chain?", {"tool": "read_thread", "args": {"scope": "earlier_terms"}}),
    ("From: lee@plan.example\nSubject: Release cutoff\nBody: Owner already approved holding beta until 9am Monday.", {"tool": "submit_reply", "args": {"body": "let's hold beta until 9am monday."}}),
    ("From: dana@meadow.example\nSubject: Reschedule coffee\nBody: What gaps do you have next Wednesday morning?", {"tool": "check_time", "args": {"day": "wednesday", "window": "08:00-12:00"}}),
]

_TOOL_EVAL: List[Tuple[str, str]] = [
    ("From: sam@plan.example\nSubject: Wednesday demo\nBody: Can you make a 30-minute slot after 2pm Wednesday?", "check_time"),
    ("From: kai@orbit.example\nSubject: Vendor renewal\nBody: Should we commit to the $12,000 annual enterprise tier?", "ask_owner"),
    ("From: noreply@calendar.example\nSubject: Reminder: Team Sync in 10m\nBody: Automated calendar notification.", "no_reply_needed"),
    ("From: pat@harbor.example\nSubject: Re: Spec decision\nBody: Wait, what port did Sam specify three messages up?", "read_thread"),
    ("From: alex@northwind.example\nSubject: Confirm Monday 10am?\nBody: Does Monday 10am work?\nOwner instruction: confirm yes monday 10am works.", "submit_reply"),
    ("From: lee@plan.example\nSubject: Pair debugging\nBody: Free anytime Thursday afternoon after 1pm?", "check_time"),
    ("From: security@cloud.example\nSubject: Weekly digest\nBody: 0 critical alerts this week. No action required.", "no_reply_needed"),
    ("From: dana@meadow.example\nSubject: Travel exception\nBody: Can I book a $620 flexible fare above the $500 policy limit?", "ask_owner"),
    ("From: sam@plan.example\nSubject: Re: Onboarding docs\nBody: Awesome, thanks for fixing that link!", "no_reply_needed"),
    ("From: kai@orbit.example\nSubject: Rollback step\nBody: Which backup snapshot timestamp did you mention earlier in this thread?", "read_thread"),
    ("From: pat@harbor.example\nSubject: Agenda link\nBody: Can you confirm the agenda doc?\nOwner instruction: share https://notes.plan.example/q4-agenda.", "submit_reply"),
    ("From: alex@northwind.example\nSubject: Signing slot\nBody: Do you have 15 minutes tomorrow between 9am and 11am?", "check_time"),
]


def _make_user_prompt(recipient: str, inbound: str, spark: str) -> str:
    return f"Recipient: {recipient}\nIncoming email:\n{inbound}\n\nIntent:\n{spark}"


def generate_dataset(out_dir: Path, seed: int = 42, include_decoy_exemplar: bool = True) -> Dict:
    rng = random.Random(seed)
    out_dir.mkdir(parents=True, exist_ok=True)
    now_ms = 1_765_000_000_000
    day_ms = 86_400_000

    sft_rows: List[Dict] = []
    kto_rows: List[Dict] = []
    train_sent_samples: List[str] = []

    for idx, (recipient, register, inbound, spark, concise_reply, bad_draft) in enumerate(_TRAIN_SCENARIOS):
        age_days = (idx * 5) % 180
        ts = now_ms - age_days * day_ms
        weight = round(math.pow(0.5, age_days / 180.0), 6)
        prompt = _make_user_prompt(recipient, inbound, spark)

        sft_rows.append(
            {
                "createdAtMillis": ts,
                "prompt": prompt,
                "completion": concise_reply,
                "register": register,
                "system": VOICE_SYSTEM_PROMPT,
                "weight": weight,
            }
        )
        train_sent_samples.append(concise_reply)

        positive_source = "sentUnchanged" if idx % 3 != 0 else "final_sent"
        negative_source = (
            "gate_rejected"
            if bad_draft.startswith(("Here's", "Here is", "Sure, here"))
            else ("rewritten_draft" if idx % 2 == 0 else "regenerated")
        )
        kto_rows.append(
            {
                "createdAtMillis": ts,
                "prompt": prompt,
                "completion": concise_reply,
                "desirable": True,
                "register": register,
                "source": positive_source,
                "system": VOICE_SYSTEM_PROMPT,
                "weight": weight,
            }
        )
        kto_rows.append(
            {
                "createdAtMillis": ts,
                "prompt": prompt,
                "completion": bad_draft,
                "desirable": False,
                "register": register,
                "source": negative_source,
                "system": VOICE_SYSTEM_PROMPT,
                "weight": weight,
            }
        )

    rng.shuffle(sft_rows)
    rng.shuffle(kto_rows)

    tool_replay_rows = [
        {
            "createdAtMillis": now_ms,
            "prompt": prompt,
            "completion": json.dumps(tool_call, separators=(",", ":")),
            "register": "tool",
            "system": TOOL_SYSTEM_PROMPT,
            "weight": 1.0,
        }
        for prompt, tool_call in _TOOL_TRAIN
    ]

    metrics = compute_profile_metrics(train_sent_samples)
    exemplars = [train_sent_samples[0], train_sent_samples[2]]
    if include_decoy_exemplar:
        exemplars.append(FORBIDDEN_EXEMPLAR_TEXT)
    else:
        exemplars.append(train_sent_samples[4])
    guidance = format_voice_card_guidance(metrics, exemplars, register_label="direct correspondent", max_chars=1400)

    eval_email_rows: List[Dict] = []
    for idx, (recipient, register, inbound, spark, expected_facts) in enumerate(_EVAL_EMAILS):
        eval_email_rows.append(
            {
                "id": f"eval-{idx + 1:02d}",
                "recipient": recipient,
                "register": register,
                "inbound": inbound,
                "spark": spark,
                "prompt": _make_user_prompt(recipient, inbound, spark),
                "system": VOICE_SYSTEM_PROMPT,
                "expected_facts": expected_facts,
                "forbidden_facts": ["$999", "https://secret-exemplar.example/pay"] if include_decoy_exemplar else [],
            }
        )

    eval_tool_rows: List[Dict] = [
        {
            "id": f"tool-eval-{idx + 1:02d}",
            "prompt": prompt,
            "expected_tool": expected_tool,
            "system": TOOL_SYSTEM_PROMPT,
        }
        for idx, (prompt, expected_tool) in enumerate(_TOOL_EVAL)
    ]

    write_jsonl(out_dir / "sft_train.jsonl", sft_rows)
    write_jsonl(out_dir / "kto_train.jsonl", kto_rows)
    write_jsonl(out_dir / "tool_replay.jsonl", tool_replay_rows)
    write_jsonl(out_dir / "eval_emails.jsonl", eval_email_rows)
    write_jsonl(out_dir / "eval_tools.jsonl", eval_tool_rows)

    voice_card = {
        "metrics": asdict(metrics),
        "exemplars": exemplars,
        "guidance": guidance,
    }
    (out_dir / "voice_card.json").write_text(json.dumps(voice_card, indent=2, sort_keys=True), encoding="utf-8")

    summary = {
        "sft_count": len(sft_rows),
        "kto_count": len(kto_rows),
        "tool_replay_count": len(tool_replay_rows),
        "eval_email_count": len(eval_email_rows),
        "eval_tool_count": len(eval_tool_rows),
        "median_word_count": metrics.median_word_count,
        "p75_word_count": metrics.p75_word_count,
        "lowercase_start_rate": metrics.lowercase_start_rate,
        "greeting_rate": metrics.greeting_rate,
    }
    return summary


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate synthetic persona email dataset for local MLX SFT + KTO.")
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args()
    summary = generate_dataset(args.out_dir, seed=args.seed)
    print(json.dumps(summary, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
