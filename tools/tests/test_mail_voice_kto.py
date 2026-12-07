import json
from pathlib import Path
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import unittest
from urllib.request import Request, urlopen
import zlib

REPO_ROOT = Path(__file__).resolve().parents[2]
MAIL_VOICE_DIR = REPO_ROOT / "tools" / "mail-voice"
if str(MAIL_VOICE_DIR) not in sys.path:
    sys.path.insert(0, str(MAIL_VOICE_DIR))

from arena_server import (
    DEFAULT_CONDITIONS,
    MODEL_LABELS,
    build_arena_pairs,
    create_arena_server,
    load_trial_items,
    parse_report_drafts,
)
from extract_beta_dataset import (
    decode_prepared_authored_text,
    extract_from_cache,
    is_clean_voice_sample,
    strip_inline_inbound_paste,
    strip_residual_quoted_tail,
)
from run_real_trial import (
    AUTONOMOUS_HOLD_JUDGE_SYSTEM_PROMPT,
    JUDGE_SYSTEM_PROMPT,
    REAL_MAIL_SYSTEM_PROMPT,
    _clean_generation,
    _extract_human_first_name,
    _is_hold_response,
    _refresh_eval_item_cards,
    build_judge_prompt,
    build_mail_user_prompt,
    check_terse_spark_bounds,
    format_sender_label,
    parse_fidelity_response,
    parse_judge_response,
    parse_mode_response,
    parse_triage_response,
)
from generate_synthetic_voice_dataset import generate_dataset
from kto_math import (
    compute_z0,
    kto_loss_scalar,
    load_kto_records,
    load_sft_records,
    validate_kto_record,
)
from voice_gate import (
    Violation,
    VoiceEvaluation,
    compute_profile_metrics,
    count_ungrounded_facts,
    evaluate,
    format_voice_card_guidance,
    is_self_addressed,
    retry_hint,
)


class MailVoiceKTOUnitTests(unittest.TestCase):
    def test_voice_gate_parity_with_swift_rules(self) -> None:
        concise_profile = compute_profile_metrics([
            "yes, 2pm works.",
            "i can review tonight.",
            "sounds good to me.",
        ])
        em_dash_profile = compute_profile_metrics([
            "yes — 2pm works.",
            "i can review tonight.",
            "sounds good to me.",
        ])

        self.assertFalse(evaluate("   ", "Hi?", concise_profile).passed_hard_checks)
        self.assertFalse(evaluate("See you on [Insert Date].", "When?", concise_profile).passed_hard_checks)
        self.assertFalse(evaluate("Here's a draft reply:\nYes, works.", "Tuesday?", concise_profile).passed_hard_checks)
        self.assertFalse(evaluate("Sure, here is a draft:\nYes.", "Tuesday?", concise_profile).passed_hard_checks)
        header_eval = evaluate("Subject: Re: Sync\nSounds good.", "Sync?", concise_profile)
        self.assertFalse(header_eval.passed_hard_checks)
        self.assertIn("leaked_header", {v.code for v in header_eval.violations})
        header_hint = retry_hint(header_eval)
        self.assertIsNotNone(header_hint)
        self.assertIn("Subject:", header_hint or "")
        self.assertIsNotNone(retry_hint(evaluate("See you on [Insert Date].", "When?", concise_profile)))
        self.assertFalse(evaluate("the time is the time is the time is the time", "When?", concise_profile).passed_hard_checks)
        self.assertFalse(evaluate("Hi Peer, I tried calling 00000000000000000000", "Call me?", concise_profile).passed_hard_checks)
        self.assertFalse(evaluate("ok ok ok ok ok", "Works?", concise_profile).passed_hard_checks)
        self.assertTrue(evaluate("Sure, Tuesday at 2pm works.", "Tuesday at 2pm?", concise_profile).passed_hard_checks)

        slop = (
            "Hope this finds you well! Thank you for reaching out. I'd be happy to help — "
            "it's not just about speed, it's about trust. Please don't hesitate to reach out "
            "if you have any further questions."
        )
        slop_eval = evaluate(slop, "Can you check?", concise_profile)
        slop_codes = {v.code for v in slop_eval.violations}
        self.assertTrue(slop_eval.passed_hard_checks)
        self.assertLess(slop_eval.score, 0.25)
        self.assertTrue({"hope_this_finds_you_well", "thank_you_for_reaching_out", "happy_to_help", "ai_antithesis", "dont_hesitate", "em_dash"}.issubset(slop_codes))

        dashed = "yes — let's do Thursday afternoon."
        self.assertIn("em_dash", {v.code for v in evaluate(dashed, "Thursday?", concise_profile).violations})
        self.assertNotIn("em_dash", {v.code for v in evaluate(dashed, "Thursday?", em_dash_profile).violations})

        inbound = "Can you review the architecture proposal before Thursday's engineering meeting and confirm the database migration timeline?"
        inflated_recap = (
            "Dear Alex,\nRegarding your message about the architecture proposal before Thursday's engineering "
            "meeting and database migration timeline, I wanted to follow up carefully. "
            + " ".join(["Everything looks aligned across the schedule."] * 14)
        )
        recap_eval = evaluate(inflated_recap, inbound, concise_profile)
        recap_codes = {v.code for v in recap_eval.violations}
        self.assertTrue({"formal_greeting_mismatch", "inbound_recap", "length_inflation"}.issubset(recap_codes))

        self.assertEqual(
            count_ungrounded_facts(
                "9:30 am works.",
                allowed_sources=("Move standup to 9:30am?", "9:30am good"),
                forbidden_sources=("$999", "https://secret-exemplar.example/pay"),
            ),
            0,
        )
        self.assertEqual(
            count_ungrounded_facts(
                "sending the $999 receipt via https://secret-exemplar.example/pay now.",
                allowed_sources=("Move standup to 9:30am?", "9:30am good"),
                forbidden_sources=("$999", "https://secret-exemplar.example/pay"),
            ),
            2,
        )

    def test_kto_math_z0_and_monotonic_gradient_directions(self) -> None:
        self.assertEqual(compute_z0([]), 0.0)
        self.assertEqual(compute_z0([-1.2, -0.4, 0.1]), 0.0)
        self.assertAlmostEqual(compute_z0([0.2, 0.6, 1.0]), 0.6, places=6)

        z0 = 0.4
        eps = 1e-4
        loss_des_low = kto_loss_scalar(0.0, z0=z0, desirable=True, beta=0.1)
        loss_des_high = kto_loss_scalar(2.0, z0=z0, desirable=True, beta=0.1)
        self.assertLess(loss_des_high, loss_des_low)
        grad_des = (kto_loss_scalar(1.0 + eps, z0=z0, desirable=True, beta=0.1) - kto_loss_scalar(1.0 - eps, z0=z0, desirable=True, beta=0.1)) / (2 * eps)
        self.assertLess(grad_des, 0.0)

        loss_und_low = kto_loss_scalar(-2.0, z0=z0, desirable=False, beta=0.1)
        loss_und_high = kto_loss_scalar(2.0, z0=z0, desirable=False, beta=0.1)
        self.assertLess(loss_und_low, loss_und_high)
        grad_und = (kto_loss_scalar(1.0 + eps, z0=z0, desirable=False, beta=0.1) - kto_loss_scalar(1.0 - eps, z0=z0, desirable=False, beta=0.1)) / (2 * eps)
        self.assertGreater(grad_und, 0.0)

    def test_synthetic_dataset_determinism_and_schema(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            dir_a = Path(tmp) / "a"
            dir_b = Path(tmp) / "b"
            summary_a = generate_dataset(dir_a, seed=42)
            summary_b = generate_dataset(dir_b, seed=42)
            self.assertEqual(summary_a, summary_b)
            self.assertEqual(summary_a["sft_count"], 60)
            self.assertEqual(summary_a["kto_count"], 120)
            self.assertEqual(summary_a["tool_replay_count"], 12)
            self.assertEqual(summary_a["eval_email_count"], 20)
            self.assertEqual(summary_a["eval_tool_count"], 12)

            for fname in ("sft_train.jsonl", "kto_train.jsonl", "tool_replay.jsonl", "eval_emails.jsonl", "eval_tools.jsonl", "voice_card.json"):
                self.assertEqual((dir_a / fname).read_text(encoding="utf-8"), (dir_b / fname).read_text(encoding="utf-8"))

            sft_records = load_sft_records(dir_a / "sft_train.jsonl")
            self.assertEqual(len(sft_records), 60)
            self.assertTrue(all(0.0 < rec.weight <= 1.0 for rec in sft_records))

            kto_raw = [json.loads(line) for line in (dir_a / "kto_train.jsonl").read_text(encoding="utf-8").splitlines() if line.strip()]
            for item in kto_raw:
                self.assertIsNone(validate_kto_record(item))
            kto_records = load_kto_records(dir_a / "kto_train.jsonl")
            self.assertEqual(sum(1 for r in kto_records if r.desirable), 60)
            self.assertEqual(sum(1 for r in kto_records if not r.desirable), 60)

    @staticmethod
    def _encode_mbz1(payload: dict) -> bytes:
        raw = json.dumps(payload).encode("utf-8")
        comp = zlib.compressobj(level=6, wbits=-15)
        deflated = comp.compress(raw) + comp.flush()
        return b"MBZ1" + len(raw).to_bytes(4, "big") + deflated

    def test_extract_beta_cache_decodes_legacy_versions_strips_quotes_and_splits_chronologically(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cache_dir = Path(tmp) / "Cache"
            out_dir = Path(tmp) / "out"
            cache_dir.mkdir(parents=True, exist_ok=True)
            idx = sqlite3.connect(cache_dir / "index.sqlite")
            blobs = sqlite3.connect(cache_dir / "blobs.sqlite")

            idx.executescript("""
                CREATE TABLE account(account_pk INTEGER PRIMARY KEY, email TEXT NOT NULL);
                CREATE TABLE label(label_pk INTEGER PRIMARY KEY, account_pk INTEGER NOT NULL, gmail_id TEXT NOT NULL, name TEXT, kind INTEGER);
                CREATE TABLE message(
                    msg_pk INTEGER PRIMARY KEY,
                    account_pk INTEGER NOT NULL,
                    gmail_id TEXT NOT NULL,
                    thread_pk INTEGER NOT NULL,
                    internal_date INTEGER NOT NULL,
                    fetch_state INTEGER NOT NULL,
                    flags INTEGER NOT NULL,
                    vis INTEGER NOT NULL,
                    recipients TEXT,
                    subject TEXT
                );
                CREATE TABLE message_label(msg_pk INTEGER NOT NULL, label_pk INTEGER NOT NULL);
            """)
            blobs.executescript("""
                CREATE TABLE content(account TEXT NOT NULL, gmail_id TEXT NOT NULL, content_rev INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(account, gmail_id));
                CREATE TABLE prepared(account TEXT NOT NULL, gmail_id TEXT NOT NULL, prep_version INTEGER NOT NULL, body BLOB NOT NULL, source_rev INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(account, gmail_id));
            """)

            account = "noor@plan.example"
            idx.execute("INSERT INTO account(account_pk, email) VALUES (1, ?)", (account,))
            idx.execute("INSERT INTO label(label_pk, account_pk, gmail_id, name, kind) VALUES (10, 1, 'SENT', 'Sent', 0)")

            base_ms = 1_765_000_000_000
            day = 86_400_000
            msg_pk = 1
            for i in range(18):
                thread_pk = i + 1
                in_gid = f"in-{i}"
                out_gid = f"out-{i}"
                t_in = base_ms - (30 - i) * day
                t_out = t_in + 3_600_000
                ver = 14 if i % 3 == 0 else (15 if i % 3 == 1 else 16)
                recipient = "sam@plan.example" if i % 2 == 0 else "partner@external.example"
                rec_json = json.dumps({"to": [recipient], "cc": [], "bcc": []})

                idx.execute(
                    "INSERT INTO message VALUES (?, 1, ?, ?, ?, 2, 0, 0, ?, ?)",
                    (msg_pk, in_gid, thread_pk, t_in, rec_json, f"Re: Topic {i}"),
                )
                in_blob = self._encode_mbz1({
                    "version": ver,
                    "shownAsText": False,
                    "text": {"blocks": [
                        {"kind": {"paragraph": {}}, "runs": [{"text": f"Can we finalize schedule item {i} before tomorrow?", "link": None}]},
                        {"kind": {"fineprint": {}}, "runs": [{"text": "Footer disclaimer text", "link": None}]},
                    ]},
                })
                blobs.execute("INSERT INTO content VALUES (?, ?, 1)", (account, in_gid))
                blobs.execute("INSERT INTO prepared VALUES (?, ?, ?, ?, 1)", (account, in_gid, ver, in_blob))
                msg_pk += 1

                idx.execute(
                    "INSERT INTO message VALUES (?, 1, ?, ?, ?, 2, 1, 0, ?, ?)",
                    (msg_pk, out_gid, thread_pk, t_out, rec_json, f"Re: Topic {i}"),
                )
                idx.execute("INSERT INTO message_label VALUES (?, 10)", (msg_pk,))
                out_blob = self._encode_mbz1({
                    "version": ver,
                    "shownAsText": False,
                    "quoteStartsAt": 1,
                    "text": {"blocks": [
                        {"kind": {"paragraph": {}}, "runs": [{"text": f"yes, item {i} works at 2pm.\n\nOn Mon, Dec 1, Sam wrote:\n> old text", "link": None}]},
                        {"kind": {"paragraph": {}}, "runs": [{"text": "Hope this finds you well! Leaked quoted paragraph", "link": None}]},
                    ]},
                })
                blobs.execute("INSERT INTO content VALUES (?, ?, 1)", (account, out_gid))
                blobs.execute("INSERT INTO prepared VALUES (?, ?, ?, ?, 1)", (account, out_gid, ver, out_blob))
                msg_pk += 1

            idx.commit()
            blobs.commit()
            idx.close()
            blobs.close()

            self.assertTrue(is_clean_voice_sample("yes, item 1 works at 2pm."))
            self.assertFalse(is_clean_voice_sample("Out of office until Monday."))

            summary = extract_from_cache(
                cache_dir=cache_dir,
                out_dir=out_dir,
                account_pk=1,
                train_count=12,
                eval_count=4,
            )
            self.assertEqual(summary["eval_count"], 4)
            self.assertEqual(summary["train_count"], 12)
            self.assertLess(summary["max_train_millis"], summary["min_eval_millis"])

            eval_rows = [json.loads(line) for line in (out_dir / "eval_raw.jsonl").read_text(encoding="utf-8").splitlines() if line.strip()]
            train_rows = [json.loads(line) for line in (out_dir / "train_raw.jsonl").read_text(encoding="utf-8").splitlines() if line.strip()]
            self.assertTrue(all("Leaked quoted" not in row["reply"] and "old text" not in row["reply"] for row in eval_rows + train_rows))
            direct_evals = [row for row in eval_rows if row["recipient"] == "sam@plan.example"]
            self.assertTrue(all(row["register"] == "directRecipient" for row in direct_evals))
            self.assertTrue(all("Owner voice (" in row["voice_card_guidance"] for row in eval_rows))
            self.assertTrue(all("Owner voice (" in row["voice_card_rules_only"] for row in eval_rows))
            self.assertTrue(all("Owner voice reference" not in row["voice_card_rules_only"] for row in eval_rows))

    def test_arena_thread_hydration_blindness_leaderboard_and_kto_export(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache_dir = root / "Cache"
            trial_dir = root / "trial"
            extracted_dir = trial_dir / "extracted"
            cache_dir.mkdir(parents=True, exist_ok=True)
            extracted_dir.mkdir(parents=True, exist_ok=True)

            idx = sqlite3.connect(cache_dir / "index.sqlite")
            blobs = sqlite3.connect(cache_dir / "blobs.sqlite")
            idx.executescript("""
                CREATE TABLE account(account_pk INTEGER PRIMARY KEY, email TEXT NOT NULL);
                CREATE TABLE message(
                    msg_pk INTEGER PRIMARY KEY,
                    account_pk INTEGER NOT NULL,
                    gmail_id TEXT NOT NULL,
                    thread_pk INTEGER NOT NULL,
                    internal_date INTEGER NOT NULL,
                    fetch_state INTEGER NOT NULL,
                    flags INTEGER NOT NULL,
                    vis INTEGER NOT NULL,
                    from_addr TEXT,
                    from_name TEXT,
                    subject TEXT,
                    snippet TEXT
                );
            """)
            blobs.executescript("""
                CREATE TABLE content(account TEXT NOT NULL, gmail_id TEXT NOT NULL, content_rev INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(account, gmail_id));
                CREATE TABLE prepared(account TEXT NOT NULL, gmail_id TEXT NOT NULL, prep_version INTEGER NOT NULL, body BLOB NOT NULL, source_rev INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(account, gmail_id));
            """)

            owner = "noor@plan.example"
            idx.execute("INSERT INTO account VALUES (1, ?)", (owner,))
            eval_specs = [
                ("real-eval-01", "sam@plan.example", "Schedule sync", "Earlier note from Noor.", "Can we move Thursday sync to 2pm?", "yes, 2pm Thursday works."),
                ("real-eval-02", "alex@outside.example", "Contract PDF", "Sent draft v1.", "Did finance sign the PDF yet?", "signed and attached below."),
            ]
            msg_pk = 1
            raw_rows = []
            email_rows = []
            report_lines = ["# Trial Report", "", "## Side-by-Side Held-Out Real Emails", ""]

            for eid, peer, subj, m1_txt, m2_txt, owner_reply in eval_specs:
                tpk = msg_pk
                ts0 = 1_765_000_000_000 + tpk * 1000
                g1 = f"{eid}-m1"
                g2 = f"{eid}-m2"
                g3 = f"{eid}-reply"
                idx.execute(
                    "INSERT INTO message VALUES (?, 1, ?, ?, ?, 2, 1, 0, ?, ?, ?, ?)",
                    (msg_pk, g1, tpk, ts0, owner, "Noor Haddad", subj, m1_txt),
                )
                msg_pk += 1
                idx.execute(
                    "INSERT INTO message VALUES (?, 1, ?, ?, ?, 2, 0, 0, ?, ?, ?, ?)",
                    (msg_pk, g2, tpk, ts0 + 500, peer, "Peer Contact", subj, m2_txt),
                )
                msg_pk += 1
                idx.execute(
                    "INSERT INTO message VALUES (?, 1, ?, ?, ?, 2, 1, 0, ?, ?, ?, ?)",
                    (msg_pk, g3, tpk, ts0 + 900, owner, "Noor Haddad", subj, owner_reply),
                )
                msg_pk += 1

                for gid, text in ((g1, m1_txt), (g2, m2_txt)):
                    blobs.execute("INSERT INTO content VALUES (?, ?, 1)", (owner, gid))
                    blob = self._encode_mbz1({
                        "version": 15,
                        "shownAsText": False,
                        "text": {"blocks": [{"kind": {"paragraph": {}}, "runs": [{"text": text, "link": None}]}]},
                    })
                    blobs.execute("INSERT INTO prepared VALUES (?, ?, 15, ?, 1)", (owner, gid, blob))

                raw_rows.append({"eval_id": eid, "id": g3, "subject": subj, "createdAtMillis": ts0 + 900})
                email_rows.append({
                    "eval_id": eid,
                    "register": "directRecipient" if peer.endswith("plan.example") else "external",
                    "recipient": peer,
                    "inbound": m2_txt,
                    "spark": f"owner replies about {subj.lower()}",
                    "prompt": f"Recipient: {peer}\nIncoming email:\n{m2_txt}",
                    "system": "Write email reply.",
                    "owner_reply": owner_reply,
                })
                report_lines.append(f"### {eid} (`directRecipient`, recipient domain: `plan.example`)")
                report_lines.append(f"- **`base_zero_shot` (9w, score=0.9, edit=0.8, clean):** Dear Sam, hope this finds you well | yes.")
                report_lines.append(f"- **`track1_voice_card` (5w, score=1.0, edit=0.2, clean):** Yes, 2pm Thursday works fine.")
                report_lines.append(f"- **`phase2_sft_lora` (4w, score=1.0, edit=0.1, clean):** yes, 2pm Thursday works.")
                report_lines.append(f"- **`phase2_sft_kto_lora` (4w, score=1.0, edit=0.1, clean):** yes, 2pm Thursday works.")
                report_lines.append("")

            idx.commit()
            blobs.commit()
            idx.close()
            blobs.close()

            (extracted_dir / "extract_summary.json").write_text(json.dumps({"account_pk": 1}), encoding="utf-8")
            (extracted_dir / "eval_raw.jsonl").write_text("\n".join(json.dumps(r) for r in raw_rows) + "\n", encoding="utf-8")
            (trial_dir / "eval_emails.jsonl").write_text("\n".join(json.dumps(r) for r in email_rows) + "\n", encoding="utf-8")
            (trial_dir / "report.md").write_text("\n".join(report_lines), encoding="utf-8")

            parsed = parse_report_drafts(trial_dir / "report.md")
            self.assertEqual(parsed["real-eval-01"]["base_zero_shot"], "Dear Sam, hope this finds you well | yes.")

            items = load_trial_items(trial_dir, cache_dir=cache_dir)
            self.assertEqual(len(items), 2)
            self.assertEqual(len(items[0]["messages"]), 2)
            self.assertEqual(items[0]["messages"][0]["is_from_me"], True)
            self.assertEqual(items[0]["messages"][1]["body"], "Can we move Thursday sync to 2pm?")

            pairs = build_arena_pairs(items, conditions=DEFAULT_CONDITIONS, seed=42)
            self.assertTrue(all(
                " ".join(p["left_text"].lower().split()) != " ".join(p["right_text"].lower().split())
                for p in pairs
            ))
            self.assertGreaterEqual(len(pairs), 10)

            server = create_arena_server(trial_dir=trial_dir, cache_dir=cache_dir, port=0, seed=42)
            port = server.server_address[1]
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                html = urlopen(f"http://127.0.0.1:{port}/").read().decode("utf-8")
                self.assertIn("A is better", html)
                self.assertIn("B is better", html)
                self.assertIn("They're equal", html)
                self.assertIn("Both are bad", html)

                state = json.loads(urlopen(f"http://127.0.0.1:{port}/api/state").read().decode("utf-8"))
                self.assertEqual(len(state["pairs"]), len(pairs))
                first_pair = state["pairs"][0]
                self.assertNotIn("left_model", first_pair)
                self.assertNotIn("right_model", first_pair)
                self.assertNotIn("owner_reply", first_pair)
                self.assertNotIn("revealed", first_pair)

                def post_json(path: str, payload: dict) -> dict:
                    req = Request(
                        f"http://127.0.0.1:{port}{path}",
                        data=json.dumps(payload).encode("utf-8"),
                        headers={"Content-Type": "application/json"},
                        method="POST",
                    )
                    return json.loads(urlopen(req).read().decode("utf-8"))

                v1 = post_json("/api/vote", {
                    "pair_id": pairs[0]["pair_id"],
                    "choice": "a",
                    "tags": ["sounds_like_me"],
                    "note": "Crisper phrasing",
                })
                self.assertTrue(v1["ok"])
                self.assertEqual(v1["progress"]["voted_count"], 1)

                v2 = post_json("/api/vote", {
                    "pair_id": pairs[1]["pair_id"],
                    "choice": "equal",
                    "tags": ["good_facts"],
                })
                self.assertEqual(v2["progress"]["voted_count"], 2)

                v3 = post_json("/api/vote", {
                    "pair_id": pairs[2]["pair_id"],
                    "choice": "both_bad",
                    "tags": ["too_robotic", "too_formal"],
                    "note": "Neither captured my voice",
                    "rewrite": "thursday 2pm works great.",
                })
                self.assertEqual(v3["progress"]["voted_count"], 3)

                kto_lines = [
                    json.loads(line)
                    for line in (trial_dir / "arena_kto_export.jsonl").read_text(encoding="utf-8").splitlines()
                    if line.strip()
                ]
                self.assertEqual(len(kto_lines), 7)
                self.assertTrue(all(validate_kto_record(rec) is None for rec in kto_lines))
                rewrites = [rec for rec in kto_lines if rec["source"] == "human_arena_rewrite"]
                self.assertEqual(len(rewrites), 1)
                self.assertTrue(rewrites[0]["desirable"])
                self.assertEqual(rewrites[0]["completion"], "thursday 2pm works great.")

                lb = json.loads(urlopen(f"http://127.0.0.1:{port}/api/leaderboard").read().decode("utf-8"))
                self.assertEqual(lb["progress"]["voted_count"], 3)
                self.assertEqual(len(lb["models"]), 4)
                self.assertGreaterEqual(len(lb["recent_notes"]), 3)

                unv = post_json("/api/unvote", {"pair_id": pairs[1]["pair_id"]})
                self.assertTrue(unv["removed"])
                self.assertEqual(unv["progress"]["voted_count"], 2)

                eval2_pairs = [p for p in pairs if p["eval_id"] == "real-eval-02"]
                self.assertGreaterEqual(len(eval2_pairs), 2)
                kto_before = (trial_dir / "arena_kto_export.jsonl").read_text(encoding="utf-8")
                lb_before = json.loads(urlopen(f"http://127.0.0.1:{port}/api/leaderboard").read().decode("utf-8"))
                cmp_before = sum(m["comparisons"] for m in lb_before["models"])

                bad_resp = post_json("/api/vote", {
                    "pair_id": eval2_pairs[0]["pair_id"],
                    "choice": "bad_intent",
                    "tags": ["bad_intent"],
                    "note": "Spark missed attachment requirement",
                })
                self.assertTrue(bad_resp["ok"])
                self.assertEqual(bad_resp["progress"]["bad_intent_emails"], 1)
                self.assertGreaterEqual(len(bad_resp["propagated_votes"]), 1)

                kto_after = (trial_dir / "arena_kto_export.jsonl").read_text(encoding="utf-8")
                self.assertEqual(kto_before, kto_after)
                lb_after = json.loads(urlopen(f"http://127.0.0.1:{port}/api/leaderboard").read().decode("utf-8"))
                self.assertEqual(lb_after["bad_intent_emails"], 1)
                self.assertEqual(sum(m["comparisons"] for m in lb_after["models"]), cmp_before)

                unv_bad = post_json("/api/unvote", {"pair_id": eval2_pairs[0]["pair_id"]})
                self.assertEqual(unv_bad["progress"]["bad_intent_emails"], 0)
                self.assertGreaterEqual(len(unv_bad["cleared_pair_ids"]), 2)
            finally:
                server.shutdown()
                server.server_close()

    def test_mobile_footer_inline_paste_and_thread_context(self) -> None:
        self.assertEqual(
            strip_residual_quoted_tail("sounds good.\n\nSent from Banana"),
            "sounds good.",
        )
        self.assertEqual(
            strip_residual_quoted_tail("see you at 2pm.\n\nSent from my iPhone\n"),
            "see you at 2pm.",
        )

        inbound = (
            "Hi Noor,\nCould you review the updated partner term sheet before Friday morning "
            "and confirm whether section four works for the team?"
        )
        pasted_reply = (
            "Will take a look tonight.\n\nBest,\nNoor\n\n"
            "From: Sam Contact <sam@plan.example>\nDate: Mon, Dec 1\n\n"
            "Could you review the updated partner term sheet before Friday morning "
            "and confirm whether section four works for the team?"
        )
        self.assertEqual(
            strip_inline_inbound_paste(pasted_reply, inbound),
            "Will take a look tonight.\n\nBest,\nNoor",
        )
        self.assertEqual(
            strip_inline_inbound_paste("Friday morning works for section four.", inbound),
            "Friday morning works for section four.",
        )

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache_dir = root / "Cache"
            out_dir = root / "out"
            cache_dir.mkdir(parents=True, exist_ok=True)
            idx = sqlite3.connect(cache_dir / "index.sqlite")
            blobs = sqlite3.connect(cache_dir / "blobs.sqlite")
            idx.executescript("""
                CREATE TABLE account(account_pk INTEGER PRIMARY KEY, email TEXT NOT NULL);
                CREATE TABLE label(label_pk INTEGER PRIMARY KEY, account_pk INTEGER NOT NULL, gmail_id TEXT NOT NULL, name TEXT, kind INTEGER);
                CREATE TABLE message(
                    msg_pk INTEGER PRIMARY KEY,
                    account_pk INTEGER NOT NULL,
                    gmail_id TEXT NOT NULL,
                    thread_pk INTEGER NOT NULL,
                    internal_date INTEGER NOT NULL,
                    fetch_state INTEGER NOT NULL,
                    flags INTEGER NOT NULL,
                    vis INTEGER NOT NULL,
                    from_addr TEXT,
                    from_name TEXT,
                    recipients TEXT,
                    subject TEXT
                );
                CREATE TABLE message_label(msg_pk INTEGER NOT NULL, label_pk INTEGER NOT NULL);
            """)
            blobs.executescript("""
                CREATE TABLE content(account TEXT NOT NULL, gmail_id TEXT NOT NULL, content_rev INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(account, gmail_id));
                CREATE TABLE prepared(account TEXT NOT NULL, gmail_id TEXT NOT NULL, prep_version INTEGER NOT NULL, body BLOB NOT NULL, source_rev INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(account, gmail_id));
            """)
            owner = "noor@plan.example"
            idx.execute("INSERT INTO account VALUES (1, ?)", (owner,))
            idx.execute("INSERT INTO label VALUES (10, 1, 'SENT', 'Sent', 0)")
            base_ms = 1_765_000_000_000
            day = 86_400_000
            mpk = 1
            for i in range(14):
                tpk = i + 1
                t0 = base_ms - (20 - i) * day
                rec_json = json.dumps({"to": ["sam@plan.example"], "cc": [], "bcc": []})
                in_gid = f"in-{i}"
                out_gid = f"out-{i}"
                in_body = f"Could you review schedule item {i} before Friday morning at 10am so we can confirm?"
                out_body = (
                    f"yes, item {i} looks good for 2pm.\n\nSent from Banana"
                    if i % 2 == 0
                    else f"yes, item {i} works on Thursday.\n\nBest,\nNoor\n\n{in_body}"
                )
                idx.execute(
                    "INSERT INTO message VALUES (?, 1, ?, ?, ?, 2, 0, 0, ?, ?, ?, ?)",
                    (mpk, in_gid, tpk, t0, "sam@plan.example", "Sam Contact", rec_json, f"Re: Item {i}"),
                )
                blobs.execute("INSERT INTO content VALUES (?, ?, 1)", (owner, in_gid))
                blobs.execute(
                    "INSERT INTO prepared VALUES (?, ?, 16, ?, 1)",
                    (owner, in_gid, self._encode_mbz1({"version": 16, "shownAsText": False, "text": {"blocks": [{"kind": {"paragraph": {}}, "runs": [{"text": in_body, "link": None}]}]}})),
                )
                mpk += 1

                idx.execute(
                    "INSERT INTO message VALUES (?, 1, ?, ?, ?, 2, 1, 0, ?, ?, ?, ?)",
                    (mpk, out_gid, tpk, t0 + 1000, owner, "Noor Haddad", rec_json, f"Re: Item {i}"),
                )
                idx.execute("INSERT INTO message_label VALUES (?, 10)", (mpk,))
                blobs.execute("INSERT INTO content VALUES (?, ?, 1)", (owner, out_gid))
                blobs.execute(
                    "INSERT INTO prepared VALUES (?, ?, 16, ?, 1)",
                    (owner, out_gid, self._encode_mbz1({"version": 16, "shownAsText": False, "text": {"blocks": [{"kind": {"paragraph": {}}, "runs": [{"text": out_body, "link": None}]}]}})),
                )
                mpk += 1

            idx.commit()
            blobs.commit()
            idx.close()
            blobs.close()

            summary = extract_from_cache(cache_dir=cache_dir, out_dir=out_dir, account_pk=1, train_count=10, eval_count=3)
            self.assertEqual(summary["owner_first_name"], "Noor")
            eval_rows = [json.loads(line) for line in (out_dir / "eval_raw.jsonl").read_text(encoding="utf-8").splitlines() if line.strip()]
            self.assertEqual(len(eval_rows), 3)
            for row in eval_rows:
                self.assertEqual(row["owner_first_name"], "Noor")
                self.assertEqual(row["sender_name"], "Sam Contact")
                self.assertEqual(row["sender_email"], "sam@plan.example")
                self.assertEqual(len(row["thread_messages"]), 1)
                self.assertFalse(row["thread_messages"][0]["is_from_me"])
                self.assertNotIn("Sent from Banana", row["reply"])
                self.assertNotIn("Could you review schedule item", row["reply"])

    def test_first_person_prompt_judge_parsing_and_five_condition_arena(self) -> None:
        self.assertFalse(is_clean_voice_sample("Noor reacted via Gmail"))
        self.assertFalse(is_clean_voice_sample("Sam reacted to your message"))

        item = {
            "owner_first_name": "Noor",
            "sender_name": "Sam Contact",
            "sender_email": "sam@plan.example",
            "recipient": "sam@plan.example",
            "subject": "Re: Contract",
            "inbound": "Can we finalize at 2pm?",
            "thread_messages": [
                {"sender": "Sam Contact", "is_from_me": False, "body": "Earlier draft looks fine."},
                {"sender": "Noor", "is_from_me": True, "body": "Sent updated numbers."},
                {"sender": "Sam Contact", "is_from_me": False, "body": "Can we finalize at 2pm?"},
            ],
        }
        prompt = build_mail_user_prompt(item, "pass, suggest friday 10am", mode="interactive")
        self.assertIn("You are writing an email reply as Noor replying to Sam Contact <sam@plan.example>.", prompt)
        self.assertIn("You (Noor):\nSent updated numbers.", prompt)
        self.assertIn("Your rough note:\npass, suggest friday 10am", prompt)

        auto_prompt = build_mail_user_prompt(item, "", mode="autonomous")
        self.assertNotIn("Your rough note:", auto_prompt)
        self.assertIn("based strictly on the thread above", auto_prompt)

        self.assertEqual(parse_mode_response('{"mode": "autonomous", "reason": "ack only"}'), ("autonomous", "ack only"))
        self.assertEqual(parse_mode_response('{"mode": "interactive", "reason": "needs decision"}'), ("interactive", "needs decision"))
        self.assertIsNone(check_terse_spark_bounds("pass, wish luck, boston", 25))
        self.assertIsNotNone(check_terse_spark_bounds(" ".join(["word"] * 18), 15))
        self.assertIsNotNone(check_terse_spark_bounds("Hi Sam, pass on this.", 15))
        self.assertIsNotNone(check_terse_spark_bounds("- bullet one\n- bullet two", 50))

        self.assertEqual(_clean_generation("<|channel>thought\nhidden<channel|>yes at 10am."), "yes at 10am.")
        self.assertEqual(parse_fidelity_response('{"verdict": "PASS", "reason": "exact stance"}'), (True, "exact stance"))
        self.assertEqual(parse_fidelity_response('{"verdict": "FAIL", "reason": "dropped pass"}'), (False, "dropped pass"))
        judge = parse_judge_response('```json\n{"role_ok": true, "intent_score": 5, "voice_score": 4, "send_ready": true, "issue": "none"}\n```')
        self.assertTrue(judge["send_ready"])
        self.assertEqual(judge["intent_score"], 5)

        ui_html = (MAIL_VOICE_DIR / "arena_ui.html").read_text(encoding="utf-8")
        self.assertNotIn('id="rewrite-input"', ui_html)
        self.assertIn("Autonomous", ui_html)

        arena_items = [
            {
                "eval_id": "real-eval-01",
                "drafts": {
                    "base_zero_shot": "draft a",
                    "track1_voice_card": "draft b",
                    "phase2_sft_lora": "draft c",
                    "phase2_sft_kto_lora": "draft d",
                    "gemma26b_track1": "draft e",
                    "_judge": {"base_zero_shot": {"role_ok": True}},
                },
            }
        ]
        pairs = build_arena_pairs(arena_items, seed=42)
        self.assertEqual(len(pairs), 10)
        models_in_pairs = {p["left_model"] for p in pairs} | {p["right_model"] for p in pairs}
        self.assertEqual(
            models_in_pairs,
            {"base_zero_shot", "track1_voice_card", "phase2_sft_lora", "phase2_sft_kto_lora", "gemma26b_track1"},
        )
        self.assertNotIn("_judge", models_in_pairs)

    def test_arena_mode_propagation_owner_fallback_and_by_mode_leaderboard(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            trial_dir = Path(tmp)
            email_rows = [
                {
                    "eval_id": "real-eval-01",
                    "mode": "autonomous",
                    "register": "external",
                    "recipient": "sam@plan.example",
                    "inbound": "Thanks for sending the report, I'll review after the break.",
                    "spark": "",
                    "prompt": "Write Noor's natural reply based strictly on the thread above.",
                    "system": "Write email reply.",
                    "owner_reply": "Sounds good, talk after the break.",
                },
                {
                    "eval_id": "real-eval-02",
                    "mode": "interactive",
                    "register": "external",
                    "recipient": "lee@outside.example",
                    "inbound": "Are you in for the Thursday panel?",
                    "spark": "pass, traveling",
                    "prompt": "Your rough note:\npass, traveling",
                    "system": "Write email reply.",
                    "owner_reply": "Will pass on this one since I'm traveling Thursday.",
                },
            ]
            (trial_dir / "eval_emails.jsonl").write_text(
                "\n".join(json.dumps(r) for r in email_rows) + "\n",
                encoding="utf-8",
            )
            outputs = {
                "real-eval-01": {
                    "base_zero_shot": "Sounds good.",
                    "track1_voice_card": "Sounds good, talk soon.",
                },
                "real-eval-02": {
                    "base_zero_shot": "Sure, happy to join.",
                    "track1_voice_card": "Thanks for thinking of me.",
                },
            }
            (trial_dir / "eval_outputs.json").write_text(json.dumps(outputs), encoding="utf-8")

            server = create_arena_server(trial_dir=trial_dir, cache_dir=None, port=0, seed=42)
            port = server.server_address[1]
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                state = json.loads(urlopen(f"http://127.0.0.1:{port}/api/state").read().decode("utf-8"))
                pairs_by_eval = {p["eval_id"]: p for p in state["pairs"]}
                self.assertEqual(pairs_by_eval["real-eval-01"]["mode"], "autonomous")
                self.assertEqual(pairs_by_eval["real-eval-02"]["mode"], "interactive")

                def post_json(path: str, payload: dict) -> dict:
                    req = Request(
                        f"http://127.0.0.1:{port}{path}",
                        data=json.dumps(payload).encode("utf-8"),
                        headers={"Content-Type": "application/json"},
                        method="POST",
                    )
                    return json.loads(urlopen(req).read().decode("utf-8"))

                post_json("/api/vote", {"pair_id": pairs_by_eval["real-eval-01"]["pair_id"], "choice": "a"})
                post_json("/api/vote", {"pair_id": pairs_by_eval["real-eval-02"]["pair_id"], "choice": "both_bad", "rewrite": ""})

                kto_lines = [
                    json.loads(line)
                    for line in (trial_dir / "arena_kto_export.jsonl").read_text(encoding="utf-8").splitlines()
                    if line.strip()
                ]
                fallbacks = [r for r in kto_lines if r["source"] == "human_arena_owner_fallback"]
                self.assertEqual(len(fallbacks), 1)
                self.assertTrue(fallbacks[0]["desirable"])
                self.assertEqual(fallbacks[0]["completion"], "Will pass on this one since I'm traveling Thursday.")

                lb = json.loads(urlopen(f"http://127.0.0.1:{port}/api/leaderboard").read().decode("utf-8"))
                self.assertIn("by_mode", lb)
                self.assertIn("autonomous", lb["by_mode"])
                self.assertIn("interactive", lb["by_mode"])
            finally:
                server.shutdown()
                server.server_close()

    def test_rules_only_guidance_and_extended_arena_conditions(self) -> None:
        profile = compute_profile_metrics([
            "Hi Sam, Tuesday 2pm works.",
            "Hi Sam, got the $999 receipt from https://secret-exemplar.example/pay earlier.",
            "Hi Sam, looks good to me.",
        ])
        full_card = format_voice_card_guidance(
            profile,
            exemplars=["Hi Sam, got the $999 receipt from https://secret-exemplar.example/pay earlier."],
            include_exemplars=True,
        )
        rules_only = format_voice_card_guidance(
            profile,
            exemplars=["Hi Sam, got the $999 receipt from https://secret-exemplar.example/pay earlier."],
            max_chars=650,
            include_exemplars=False,
        )
        self.assertIn("Owner voice reference", full_card)
        self.assertIn("Owner voice (", rules_only)
        self.assertIn("recipient first name", rules_only)
        self.assertIn('avoid bare "Hi."', rules_only)
        self.assertIn("Avoid:", rules_only)
        self.assertNotIn("Owner voice reference", rules_only)
        self.assertNotIn("secret-exemplar.example", rules_only)

        self.assertIn("track1_rules_only_4b", MODEL_LABELS)
        self.assertIn("phase2_sft_lora_rules", MODEL_LABELS)
        self.assertIn("gemma26b_sft_lora", MODEL_LABELS)
        self.assertIn("gemma26b_sft_lora_rules", MODEL_LABELS)
        seven_items = [
            {
                "eval_id": "real-eval-01",
                "drafts": {
                    "base_zero_shot": "draft base",
                    "track1_voice_card": "draft card",
                    "track1_rules_only_4b": "draft rules",
                    "phase2_sft_lora": "draft sft",
                    "phase2_sft_kto_lora": "draft kto",
                    "gemma26b_track1": "draft gtrack1",
                    "gemma26b_sft_lora": "draft gsft",
                },
            }
        ]
        all_pairs = build_arena_pairs(seven_items, seed=42)
        self.assertEqual(len(all_pairs), 21)
        filtered_pairs = build_arena_pairs(
            seven_items,
            conditions=("track1_rules_only_4b", "gemma26b_sft_lora"),
            seed=42,
        )
        self.assertEqual(len(filtered_pairs), 1)
        self.assertEqual(
            {filtered_pairs[0]["left_model"], filtered_pairs[0]["right_model"]},
            {"track1_rules_only_4b", "gemma26b_sft_lora"},
        )

    def test_arena_ui_inline_scripts_parse_cleanly(self) -> None:
        node_bin = shutil.which("node")
        if node_bin is None:
            self.skipTest("node is not installed")
        html = (MAIL_VOICE_DIR / "arena_ui.html").read_text(encoding="utf-8")
        scripts = re.findall(r"<script[^>]*>(.*?)</script>", html, flags=re.S)
        self.assertGreaterEqual(len(scripts), 1)
        for script in scripts:
            proc = subprocess.run(
                [node_bin, "--check"],
                input=script,
                text=True,
                capture_output=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            self.assertEqual(proc.stderr.strip(), "")

    def test_arena_independent_side_tags_and_hold_refresh_helpers(self) -> None:
        self.assertTrue(_is_hold_response("HOLD: check logs before replying."))
        self.assertFalse(_is_hold_response("Sounds good, talk soon."))

        profile = compute_profile_metrics([
            "Hi Noor, Tuesday works.",
            "Hi Noor, see you at 2pm.",
            "Hi Noor, sounds good.",
        ])
        refreshed = _refresh_eval_item_cards(
            {
                "eval_id": "real-eval-01",
                "register": "directRecipient",
                "recipient": "noor@plan.example",
                "voice_card_guidance": "Owner voice (direct correspondent): old.\nOwner voice reference (style only):\n- Hi Noor, old exemplar.",
                "voice_card_metrics": {
                    "sample_count": profile.sample_count,
                    "median_word_count": profile.median_word_count,
                    "p75_word_count": profile.p75_word_count,
                    "greeting_rate": profile.greeting_rate,
                    "top_greetings": profile.top_greetings,
                    "lowercase_start_rate": profile.lowercase_start_rate,
                    "contraction_rate": profile.contraction_rate,
                    "em_dash_rate": profile.em_dash_rate,
                    "observed_cliche_rates": profile.observed_cliche_rates,
                },
            },
            default_profile=profile,
        )
        self.assertIn("recipient first name", refreshed["voice_card_rules_only"])
        self.assertNotIn("Owner voice reference", refreshed["voice_card_rules_only"])
        self.assertIn("Hi Noor, old exemplar.", refreshed["voice_card_guidance"])

        with tempfile.TemporaryDirectory() as tmp:
            trial_dir = Path(tmp)
            email_rows = [
                {
                    "eval_id": "real-eval-01",
                    "mode": "interactive",
                    "register": "external",
                    "recipient": "sam@plan.example",
                    "inbound": "Tuesday?",
                    "spark": "yes",
                    "prompt": "Your rough note:\nyes",
                    "system": "Write reply.",
                    "owner_reply": "Yes works.",
                }
            ]
            (trial_dir / "eval_emails.jsonl").write_text(json.dumps(email_rows[0]) + "\n", encoding="utf-8")
            (trial_dir / "eval_outputs.json").write_text(
                json.dumps({"real-eval-01": {"track1_rules_only_4b": "Yes.", "gemma26b_sft_lora_rules": "Tuesday works."}}),
                encoding="utf-8",
            )
            server = create_arena_server(trial_dir=trial_dir, cache_dir=None, port=0, seed=42)
            port = server.server_address[1]
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                state = json.loads(urlopen(f"http://127.0.0.1:{port}/api/state").read().decode("utf-8"))
                pair = state["pairs"][0]
                req = Request(
                    f"http://127.0.0.1:{port}/api/vote",
                    data=json.dumps({
                        "pair_id": pair["pair_id"],
                        "choice": "b",
                        "tags_a": ["too_robotic"],
                        "tags_b": ["sounds_like_me"],
                    }).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                resp = json.loads(urlopen(req).read().decode("utf-8"))
                self.assertTrue(resp["ok"])
                left_model = resp["revealed"]["left_model"]
                right_model = resp["revealed"]["right_model"]
                lb = json.loads(urlopen(f"http://127.0.0.1:{port}/api/leaderboard").read().decode("utf-8"))
                by_model = {row["model"]: row["top_tags"] for row in lb["models"]}
                self.assertEqual(by_model[left_model], [{"tag": "too_robotic", "count": 1}])
                self.assertEqual(by_model[right_model], [{"tag": "sounds_like_me", "count": 1}])
                self.assertEqual(lb["recent_notes"][0]["tags_a"], ["too_robotic"])
                self.assertEqual(lb["recent_notes"][0]["tags_b"], ["sounds_like_me"])
            finally:
                server.shutdown()
                server.server_close()

    def test_self_addressed_gate_triage_parsing_and_no_hold_in_writer_prompt(self) -> None:
        self.assertNotIn("HOLD:", REAL_MAIL_SYSTEM_PROMPT)
        self.assertEqual(_extract_human_first_name("Sam Contact", "Noor"), "Sam")
        self.assertEqual(_extract_human_first_name("Noor Team", "Noor"), "")
        self.assertEqual(_extract_human_first_name("Support Desk", "Noor"), "")
        self.assertEqual(_extract_human_first_name("24hr Desk", "Noor"), "")

        self.assertTrue(is_self_addressed("Hi Noor, sounds good.", owner_first="Noor", sender_first="Sam"))
        self.assertTrue(is_self_addressed("Noor, thanks.", owner_first="Noor", sender_first=""))
        self.assertFalse(is_self_addressed("Hi Sam, sounds good.", owner_first="Noor", sender_first="Sam"))
        self.assertFalse(is_self_addressed("Hi Noor, sounds good.", owner_first="Noor", sender_first="Noor"))

        self_ev = VoiceEvaluation(
            score=0.0,
            passed_hard_checks=False,
            violations=[Violation(code="self_addressed", is_hard=True, penalty=1.0)],
        )
        hint = retry_hint(self_ev)
        self.assertIsNotNone(hint)
        self.assertIn("owner's own name", hint or "")

        self.assertEqual(parse_triage_response('{"action": "hold", "reason": "needs calendar check"}'), ("hold", "needs calendar check"))
        self.assertEqual(parse_triage_response('{"action": "draft", "reason": "simple ack"}'), ("draft", "simple ack"))
        self.assertEqual(parse_triage_response("HOLD: off-thread fix"), ("hold", "off-thread fix"))

    def test_loop3_name_normalization_and_judge_hold_routing(self) -> None:
        self.assertEqual(_extract_human_first_name("JANE DOE", "Noor"), "Jane")
        self.assertEqual(_extract_human_first_name("sam smith", "Noor"), "Sam")
        self.assertEqual(_extract_human_first_name("McKenna Ross", "Noor"), "McKenna")

        self.assertEqual(
            format_sender_label({"sender_name": "JANE DOE", "sender_email": "jane@plan.example"}),
            "Jane Doe <jane@plan.example>",
        )
        self.assertEqual(
            format_sender_label({"sender_name": "McKenna Ross", "sender_email": "m@plan.example"}),
            "McKenna Ross <m@plan.example>",
        )

        auto_item = {
            "owner_first_name": "Noor",
            "sender_name": "Sam Contact",
            "sender_email": "sam@plan.example",
            "inbound": "The calendar feed stopped updating with a permission error.",
            "spark": "",
            "owner_reply": "Can you try again? I think I fixed it.",
            "mode": "autonomous",
        }
        hold_sys, hold_user = build_judge_prompt(auto_item, "HOLD: Requires checking calendar permissions off-thread.")
        self.assertEqual(hold_sys, AUTONOMOUS_HOLD_JUDGE_SYSTEM_PROMPT)
        self.assertIn("evidence only", hold_user)

        draft_sys, _ = build_judge_prompt(auto_item, "Hi Sam,\nSounds good.\nNoor")
        self.assertEqual(draft_sys, JUDGE_SYSTEM_PROMPT)

        inter_item = dict(auto_item, mode="interactive", spark="check calendar feed")
        inter_hold_sys, _ = build_judge_prompt(inter_item, "HOLD: Needs calendar check.")
        self.assertEqual(inter_hold_sys, JUDGE_SYSTEM_PROMPT)

        self.assertNotIn("HOLD:", REAL_MAIL_SYSTEM_PROMPT)
        self.assertIn("rough note", REAL_MAIL_SYSTEM_PROMPT)

    def test_pi_voice_trainer_helpers_and_validation_checks(self) -> None:
        import importlib.util

        trainer_path = REPO_ROOT / "Banana" / "Pi" / "Resources" / "pi-voice-trainer.py"
        spec = importlib.util.spec_from_file_location("pi_voice_trainer", trainer_path)
        self.assertIsNotNone(spec)
        self.assertIsNotNone(spec.loader)
        prev_bytecode = sys.dont_write_bytecode
        sys.dont_write_bytecode = True
        try:
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
        finally:
            sys.dont_write_bytecode = prev_bytecode

        replay = mod.build_tool_replay_records()
        self.assertEqual(len(replay), 12)
        for row in replay:
            parsed = mod.parse_tool_json(row["completion"])
            self.assertIsNotNone(parsed)
            self.assertIn(parsed["tool"], mod.ALLOWED_TOOLS)

        class FakeLayer:
            experts = object()

            def named_modules(self):
                return [
                    ("", self),
                    ("self_attn.q_proj", object()),
                    ("self_attn.k_proj", object()),
                    ("self_attn.o_proj", object()),
                    ("mlp.gate_proj", object()),
                    ("mlp.up_proj", object()),
                    ("mlp.down_proj", object()),
                    ("experts.switch_glu.gate_proj", object()),
                    ("router.proj", object()),
                ]

        class FakeModel:
            layers = [FakeLayer()]

        keys = mod.resolve_lora_keys(FakeModel())
        self.assertEqual(
            keys,
            [
                "self_attn.q_proj",
                "self_attn.k_proj",
                "self_attn.o_proj",
                "mlp.gate_proj",
                "mlp.up_proj",
                "mlp.down_proj",
            ],
        )
        self.assertTrue(all("experts" not in k and "router" not in k for k in keys))
        self.assertEqual(mod.resolve_lora_keys(FakeModel(), "self_attn.q_proj,router.proj"), ["self_attn.q_proj"])

        cfg = mod.build_adapter_config(num_layers=8, rank=8, scale=2.0, lora_keys=keys)
        self.assertEqual(cfg["fine_tune_type"], "lora")
        self.assertEqual(cfg["num_layers"], 8)
        self.assertEqual(cfg["lora_parameters"]["rank"], 8)
        self.assertEqual(cfg["lora_parameters"]["keys"], keys)

        ok, reason = mod.check_adapter_weights_finite({"layers.0.self_attn.q_proj.lora_a": [[0.1, -0.2]]})
        self.assertTrue(ok, reason)
        bad_nan, bad_reason = mod.check_adapter_weights_finite({"layers.0.self_attn.q_proj.lora_a": [[float("nan"), 0.2]]})
        self.assertFalse(bad_nan)
        self.assertIn("non_finite_tensor", bad_reason)
        bad_empty, empty_reason = mod.check_adapter_weights_finite({})
        self.assertFalse(bad_empty)
        self.assertEqual(empty_reason, "empty_adapter_weights")

        good_verdict = mod.evaluate_validation_results(
            True,
            "ok",
            '<|channel>thought\nchecking\n<channel|>{"tool": "check_time", "args": {"day": "wednesday", "start": "14:00"}}',
            "Hi Sam,\nSounds good, thanks for confirming.",
        )
        self.assertTrue(good_verdict["passed"])
        self.assertEqual(good_verdict["tool_name"], "check_time")

        bad_tool = mod.evaluate_validation_results(True, "ok", "not json", "Hi Sam,\nSounds good.")
        self.assertFalse(bad_tool["passed"])
        self.assertIn("invalid_tool_json", bad_tool["reasons"])

        bad_leak = mod.evaluate_validation_results(
            True,
            "ok",
            '{"tool": "check_time", "args": {}}',
            "Subject: Re: Hi\nWrite the first-person email reply",
        )
        self.assertFalse(bad_leak["passed"])
        self.assertIn("reply_prompt_or_header_leak", bad_leak["reasons"])


if __name__ == "__main__":
    unittest.main()
