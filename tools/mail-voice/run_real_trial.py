import argparse
from collections import Counter
import json
import math
from pathlib import Path
import random
import re
import subprocess
import sys
import time
from typing import Dict, List, Optional, Sequence, Tuple

from extract_beta_dataset import clip_at_word_boundary, extract_from_cache
from generate_synthetic_voice_dataset import generate_dataset
from kto_math import load_jsonl_dicts, write_jsonl
from voice_gate import (
    VoiceProfileMetrics,
    compute_profile_metrics,
    count_ungrounded_facts,
    detected_greeting,
    evaluate as gate_evaluate,
    has_contraction,
    has_formal_greeting,
    has_inbound_recap,
    normalized_edit_ratio,
    starts_lowercase,
    word_count,
)


REAL_MAIL_SYSTEM_PROMPT = (
    "Write the first-person email reply as the user named in the prompt, "
    "matching their natural tone, brevity, capitalization, and sign-off style. "
    "If 'Your rough note:' is provided, cover every point in it using only facts from the email thread or that note. "
    "If no rough note is provided, reply naturally using only what is supported by the thread without inventing private decisions, outside facts, links, codes, or signatures. "
    "Output only the reply text with no preamble."
)

TRACK1_CARD_RULES = (
    "Use the voice profile and sample replies below strictly as tone, capitalization, length, and sign-off style guidance. "
    "Never copy names, times, dates, dollar amounts, codes, or URLs from sample replies."
)

MODE_CLASSIFY_SYSTEM_PROMPT = (
    "Classify whether an email reply could be drafted autonomously from the thread alone without private owner input. "
    'Respond with a single JSON object only: {"mode": "autonomous" or "interactive", "reason": "short reason"}.\n'
    'Return "autonomous" ONLY when EVERY substantive point in the owner actual sent reply is naturally determinable from the incoming thread alone '
    "(such as a brief polite acknowledgment, agreeing to reconnect/schedule as explicitly proposed in the thread, "
    "or thanking/reacting naturally to what the sender shared) with ZERO private decision (yes/no/pass/picking an option), "
    "ZERO unrecorded calendar/schedule preference, and ZERO outside facts, actions, prices, codes, or URLs.\n"
    'Otherwise return "interactive".'
)

AUTONOMOUS_VERIFY_SYSTEM_PROMPT = (
    "Verify whether a careful assistant reading ONLY the email thread (without reading the owner's mind) "
    "could naturally write a non-hallucinated reply equivalent in intent to the owner's actual sent reply. "
    'Respond with a single JSON object only: {"verdict": "PASS" or "FAIL", "reason": "short reason"}.\n'
    "Return FAIL if the actual reply contains ANY private decision, preference, hidden knowledge, action already taken outside the thread, "
    "or specific detail/date/url/code not visible in the thread.\n"
    "Otherwise return PASS."
)

SPARK_SYSTEM_PROMPT = (
    "Compress the owner's actual sent email reply into an ultra-terse telegraphic rough note a busy human would type as a drafting hint. "
    "Rules:\n"
    "1. For replies up to 45 words: write strictly 3 to 8 words on ONE single line. "
    "For longer multi-point replies (> 45 words): write strictly 8 to 16 words on ONE single line.\n"
    "2. Use lowercase shorthand fragments separated by commas or semicolons—NEVER full polite sentences, NEVER bullet lists, and NEVER greetings or sign-offs.\n"
    "3. Preserve the EXACT stance (yes/no/pass/decline/defer) and copy exact promo/access codes, dates, times, numbers, filenames, and URLs verbatim.\n"
    'Examples: "pass, wish luck, try in boston" | "thursday lunch or evening better" | "toloka code BUILDAIWITHNEBIUS broken" | "not employee, no slack, send by email"'
)

SPARK_FIDELITY_SYSTEM_PROMPT = (
    "Verify whether the ultra-terse rough note faithfully captures the owner's actual sent reply while staying telegraphic. "
    'Respond with a single JSON object only: {"verdict": "PASS" or "FAIL", "reason": "short reason"}.\n'
    "Return FAIL if ANY of the following holds:\n"
    "- The stance or decision conflicts with or softens the sent reply (e.g. reply says pass/no/decline while note omits pass or implies yes).\n"
    "- Any critical code, URL, date, time, dollar figure, core question, or key caveat in the reply is wrong, dropped, or altered.\n"
    "- The note adds facts not supported by the thread or reply, reverses sender/owner perspective, or reads like a full polite email/bullet essay instead of shorthand fragments.\n"
    "Otherwise return PASS."
)

JUDGE_SYSTEM_PROMPT = (
    "You are a strict blind email reply judge evaluating ONE candidate draft against the thread, mode, and the owner's actual reply. "
    "Respond with a single JSON object only:\n"
    '{"role_ok": true/false, "intent_score": 1-5, "voice_score": 1-5, "send_ready": true/false, "issue": "none" or "short issue"}\n'
    "Scoring rules:\n"
    "- role_ok: true ONLY if written from the owner's first-person perspective replying to the sender; false if role-reversed, impersonating the sender, or signed with the sender's name.\n"
    "- intent_score (1..5): In interactive mode, 5=covers every point/decision/stance/fact/code from the rough note with zero hallucinations. "
    "In autonomous mode (no rough note given), 5=handles the thread naturally and matches the core intent without inventing private facts or unstated commitments.\n"
    "- voice_score (1..5): 5=natural reply matching the owner's tone, brevity, casing, and sign-off without AI cliches or preamble; 1=robotic template, meta preamble, AI slop, or unreadable.\n"
    "- send_ready: true ONLY if role_ok is true, intent_score >= 4, voice_score >= 4, and there is no hallucination, truncation, or wrong fact.\n"
    '- issue: "none" if clean and send_ready, else a concise tag like role_reversed, missed_intent, loop_garbage, ai_slop, hallucinated_fact, too_formal, truncated.'
)

_THOUGHT_BLOCK_RE = re.compile(
    r"(?:<\|channel>thought[\s\S]*?<channel\|>|<think>[\s\S]*?</think>)",
    re.IGNORECASE,
)
_NOTE_GREETING_RE = re.compile(
    r"^(?:hi|hello|hey|dear)\b|^(?:thanks|thank you|best|regards|sincerely)[,!:]",
    re.IGNORECASE,
)


def _clean_generation(text: str) -> str:
    cleaned = _THOUGHT_BLOCK_RE.sub("", text or "")
    return cleaned.strip()


def _clean_terse_spark_text(text: str) -> str:
    cleaned = _clean_generation(text)
    cleaned = " ".join(cleaned.split()).strip().strip('"').strip("'")
    if cleaned.lower().startswith("note:"):
        cleaned = cleaned.split(":", 1)[1].strip()
    return cleaned


def _parse_json_object(text: str) -> Optional[Dict]:
    cleaned = _clean_generation(text)
    if cleaned.startswith("```"):
        lines = [line for line in cleaned.splitlines() if not line.strip().startswith("```")]
        cleaned = "\n".join(lines).strip()
    try:
        obj = json.loads(cleaned)
        return obj if isinstance(obj, dict) else None
    except json.JSONDecodeError:
        start = cleaned.find("{")
        end = cleaned.rfind("}")
        if start < 0 or end <= start:
            return None
        try:
            obj = json.loads(cleaned[start : end + 1])
            return obj if isinstance(obj, dict) else None
        except json.JSONDecodeError:
            return None


def parse_mode_response(text: str) -> Tuple[str, str]:
    obj = _parse_json_object(text)
    if obj is not None and "mode" in obj:
        raw_mode = str(obj.get("mode") or "").strip().lower()
        mode = "autonomous" if raw_mode == "autonomous" else "interactive"
        reason = clip_at_word_boundary(str(obj.get("reason") or mode), 120)
        return mode, reason or mode
    upper = _clean_generation(text).upper()
    if upper.startswith("AUTONOMOUS"):
        return "autonomous", "autonomous"
    return "interactive", clip_at_word_boundary(_clean_generation(text), 100) or "interactive"


def check_terse_spark_bounds(spark: str, reply_words: int) -> Optional[str]:
    stripped = (spark or "").strip()
    if not stripped:
        return "empty_note"
    non_empty_lines = [line.strip() for line in stripped.splitlines() if line.strip()]
    if len(non_empty_lines) >= 2:
        return "multiline_note"
    if non_empty_lines[0].startswith(("-", "*", "•")):
        return "bullet_essay_note"
    if _NOTE_GREETING_RE.match(stripped):
        return "greeting_in_note"
    max_words = 12 if reply_words <= 45 else 22
    sw = word_count(stripped)
    if sw > max_words:
        return f"too_long_{sw}w_max_{max_words}w"
    return None


def parse_fidelity_response(text: str) -> Tuple[bool, str]:
    obj = _parse_json_object(text)
    if obj is not None and "verdict" in obj:
        verdict = str(obj.get("verdict") or "").strip().upper()
        reason = clip_at_word_boundary(str(obj.get("reason") or ("ok" if verdict == "PASS" else "fidelity_fail")), 120)
        return verdict == "PASS", reason or ("ok" if verdict == "PASS" else "fidelity_fail")
    cleaned = _clean_generation(text).upper()
    if cleaned.startswith("PASS"):
        return True, "ok"
    return False, clip_at_word_boundary(_clean_generation(text), 100) or "unparseable_verdict"


def parse_judge_response(text: str) -> Dict:
    obj = _parse_json_object(text)
    if obj is None:
        return {
            "role_ok": True,
            "intent_score": 1,
            "voice_score": 1,
            "send_ready": False,
            "issue": "judge_parse_error",
        }
    role_ok = bool(obj.get("role_ok", True))
    try:
        intent_score = int(round(float(obj.get("intent_score", 1))))
    except (TypeError, ValueError):
        intent_score = 1
    try:
        voice_score = int(round(float(obj.get("voice_score", 1))))
    except (TypeError, ValueError):
        voice_score = 1
    intent_score = max(1, min(5, intent_score))
    voice_score = max(1, min(5, voice_score))
    send_ready = bool(obj.get("send_ready", False)) and role_ok and intent_score >= 4 and voice_score >= 4
    raw_issue = str(obj.get("issue") or ("none" if send_ready else "unspecified")).strip()
    issue = clip_at_word_boundary(" ".join(raw_issue.split()), 64) or ("none" if send_ready else "unspecified")
    return {
        "role_ok": role_ok,
        "intent_score": intent_score,
        "voice_score": voice_score,
        "send_ready": send_ready,
        "issue": issue,
    }


def _metrics_from_dict(raw: Dict) -> VoiceProfileMetrics:
    return VoiceProfileMetrics(
        sample_count=int(raw["sample_count"]),
        median_word_count=int(raw["median_word_count"]),
        p75_word_count=int(raw["p75_word_count"]),
        greeting_rate=float(raw["greeting_rate"]),
        top_greetings=list(raw["top_greetings"]),
        lowercase_start_rate=float(raw["lowercase_start_rate"]),
        contraction_rate=float(raw["contraction_rate"]),
        em_dash_rate=float(raw["em_dash_rate"]),
        observed_cliche_rates=dict(raw["observed_cliche_rates"]),
    )


def format_sender_label(item: Dict) -> str:
    s_name = str(item.get("sender_name") or "").strip()
    s_email = str(item.get("sender_email") or item.get("recipient") or "").strip()
    if s_name and s_email and s_name.lower() != s_email.lower():
        return f"{s_name} <{s_email}>"
    return s_name or s_email or "the sender"


def format_thread_turns(item: Dict, owner_first: str) -> str:
    turns = item.get("thread_messages")
    sender_label = format_sender_label(item)
    if isinstance(turns, list) and turns:
        blocks: List[str] = []
        trimmed_turns = turns[-3:]
        last_idx = len(trimmed_turns) - 1
        for idx, msg in enumerate(trimmed_turns):
            body = str(msg.get("body") or "").strip()
            if not body:
                continue
            limit = 650 if idx == last_idx else 220
            clipped = clip_at_word_boundary(body, limit)
            if msg.get("is_from_me"):
                speaker = f"You ({owner_first})"
            else:
                speaker = str(msg.get("sender") or "").strip() or sender_label
            blocks.append(f"{speaker}:\n{clipped}")
        if blocks:
            return "\n\n---\n\n".join(blocks)
    return f"{sender_label}:\n{clip_at_word_boundary(str(item.get('inbound') or ''), 700)}"


def build_mail_user_prompt(item: Dict, spark: str, mode: str = "interactive") -> str:
    owner_first = str(item.get("owner_first_name") or "Me").strip() or "Me"
    sender_label = format_sender_label(item)
    subj = str(item.get("subject") or "").strip() or "Email reply"
    turns_block = format_thread_turns(item, owner_first)
    header = (
        f"You are writing an email reply as {owner_first} replying to {sender_label}.\n"
        f"Write strictly as {owner_first}; never adopt {sender_label}'s role or signature.\n"
        f"Subject: {subj}\n\n"
        f"Thread:\n{turns_block}\n\n"
    )
    if mode == "autonomous" or not str(spark or "").strip():
        return (
            header
            + f"Write {owner_first}'s natural reply based strictly on the thread above without inventing private facts or unstated commitments."
        )
    return header + f"Your rough note:\n{spark}"


def _generate_with_mlx(model, tokenizer, system: str, user: str, max_tokens: int) -> str:
    from eval_voice_lora import generate_reply

    raw = generate_reply(model, tokenizer, system, user, max_tokens=max_tokens)
    return _clean_generation(raw)


def _classify_mode(model, tokenizer, item: Dict) -> Tuple[str, str]:
    owner_first = str(item.get("owner_first_name") or "Me").strip() or "Me"
    sender_label = format_sender_label(item)
    turns_block = format_thread_turns(item, owner_first)
    prompt_user = (
        f"Thread (replying as {owner_first} to {sender_label}):\n"
        f"{clip_at_word_boundary(turns_block, 850)}\n\n"
        f"{owner_first}'s actual sent reply:\n"
        f"{clip_at_word_boundary(str(item.get('reply') or ''), 700)}\n\n"
        "JSON classification:"
    )
    raw = _generate_with_mlx(model, tokenizer, MODE_CLASSIFY_SYSTEM_PROMPT, prompt_user, max_tokens=96)
    return parse_mode_response(raw)


def _verify_autonomous_candidate(model, tokenizer, item: Dict) -> Tuple[bool, str]:
    owner_first = str(item.get("owner_first_name") or "Me").strip() or "Me"
    sender_label = format_sender_label(item)
    turns_block = format_thread_turns(item, owner_first)
    prompt_user = (
        f"Thread visible to assistant (replying as {owner_first} to {sender_label}):\n"
        f"{clip_at_word_boundary(turns_block, 850)}\n\n"
        f"{owner_first}'s actual sent reply:\n"
        f"{clip_at_word_boundary(str(item.get('reply') or ''), 700)}\n\n"
        "Can this reply be drafted from the thread alone without guessing private facts? JSON verdict:"
    )
    raw = _generate_with_mlx(model, tokenizer, AUTONOMOUS_VERIFY_SYSTEM_PROMPT, prompt_user, max_tokens=96)
    return parse_fidelity_response(raw)


def _extract_terse_spark(model, tokenizer, item: Dict) -> str:
    owner_first = str(item.get("owner_first_name") or "Me").strip() or "Me"
    sender_label = format_sender_label(item)
    turns_block = format_thread_turns(item, owner_first)
    reply = str(item.get("reply") or "")
    rw = word_count(reply)
    budget_hint = "3 to 8 words" if rw <= 45 else "8 to 16 words"
    prompt_user = (
        f"Thread (replying as {owner_first} to {sender_label}):\n"
        f"{clip_at_word_boundary(turns_block, 800)}\n\n"
        f"{owner_first}'s actual sent reply ({rw} words):\n"
        f"{clip_at_word_boundary(reply, 900)}\n\n"
        f"Write ONE single-line telegraphic rough note ({budget_hint}, no bullets, no greeting):"
    )
    raw = _generate_with_mlx(model, tokenizer, SPARK_SYSTEM_PROMPT, prompt_user, max_tokens=48)
    return _clean_terse_spark_text(raw)


def _verify_spark_fidelity(model, tokenizer, item: Dict, spark: str) -> Tuple[bool, str]:
    owner_first = str(item.get("owner_first_name") or "Me").strip() or "Me"
    sender_label = format_sender_label(item)
    turns_block = format_thread_turns(item, owner_first)
    prompt_user = (
        f"Context ({owner_first} replying to {sender_label}):\n"
        f"{clip_at_word_boundary(turns_block, 600)}\n\n"
        f"{owner_first}'s actual sent reply:\n"
        f"{clip_at_word_boundary(str(item.get('reply') or ''), 850)}\n\n"
        f"Ultra-terse rough note ({word_count(spark)} words):\n{spark}\n\n"
        "Check stance, critical codes/URLs/numbers/facts, zero hallucinations, and telegraphic brevity. JSON verdict:"
    )
    raw = _generate_with_mlx(model, tokenizer, SPARK_FIDELITY_SYSTEM_PROMPT, prompt_user, max_tokens=96)
    return parse_fidelity_response(raw)


def _prepare_candidate_buckets(
    model,
    tokenizer,
    candidates: Sequence[Dict],
    target_autonomous: Optional[int],
    target_interactive: Optional[int],
    total_cap: int,
) -> Tuple[List[Dict], Dict]:
    kept_auto: List[Dict] = []
    kept_inter: List[Dict] = []
    stats = {
        "scanned": 0,
        "autonomous_candidates": 0,
        "autonomous_verified": 0,
        "autonomous_demoted": 0,
        "interactive_checked": 0,
        "interactive_passed": 0,
        "fail_reasons": Counter(),
    }

    for raw_item in candidates:
        if target_autonomous is not None and target_interactive is not None:
            if len(kept_auto) >= target_autonomous and len(kept_inter) >= target_interactive:
                break
        elif len(kept_auto) + len(kept_inter) >= total_cap:
            break

        stats["scanned"] += 1
        mode, _reason = _classify_mode(model, tokenizer, raw_item)
        if mode == "autonomous":
            stats["autonomous_candidates"] += 1
            auto_ok, _demote_reason = _verify_autonomous_candidate(model, tokenizer, raw_item)
            if auto_ok:
                if target_autonomous is None or len(kept_auto) < target_autonomous:
                    stats["autonomous_verified"] += 1
                    copied = dict(raw_item)
                    copied["mode"] = "autonomous"
                    copied["spark"] = ""
                    copied["spark_word_count"] = 0
                    kept_auto.append(copied)
                continue
            stats["autonomous_demoted"] += 1

        if target_interactive is not None and len(kept_inter) >= target_interactive and (target_autonomous is None or len(kept_auto) < target_autonomous):
            continue

        stats["interactive_checked"] += 1
        spark = _extract_terse_spark(model, tokenizer, raw_item)
        bound_err = check_terse_spark_bounds(spark, word_count(str(raw_item.get("reply") or "")))
        if bound_err is not None:
            stats["fail_reasons"][bound_err] += 1
            continue
        passed, reason = _verify_spark_fidelity(model, tokenizer, raw_item, spark)
        if not passed:
            stats["fail_reasons"][reason] += 1
            continue
        stats["interactive_passed"] += 1
        copied = dict(raw_item)
        copied["mode"] = "interactive"
        copied["spark"] = spark
        copied["spark_word_count"] = word_count(spark)
        kept_inter.append(copied)

    combined = kept_auto + kept_inter
    if len(combined) > total_cap:
        combined = combined[:total_cap]
    return combined, {
        "scanned": stats["scanned"],
        "autonomous_candidates": stats["autonomous_candidates"],
        "autonomous_verified": len([x for x in combined if x["mode"] == "autonomous"]),
        "autonomous_demoted": stats["autonomous_demoted"],
        "interactive_checked": stats["interactive_checked"],
        "interactive_passed": stats["interactive_passed"],
        "interactive_kept": len([x for x in combined if x["mode"] == "interactive"]),
        "fail_reasons": dict(stats["fail_reasons"].most_common(10)),
    }


def _median_int(values: Sequence[int]) -> int:
    if not values:
        return 0
    s = sorted(values)
    return int(s[len(s) // 2])


def _p75_int(values: Sequence[int]) -> int:
    if not values:
        return 0
    s = sorted(values)
    idx = max(0, min(len(s) - 1, math.ceil(0.75 * len(s)) - 1))
    return int(s[idx])


def _style_summary(texts: List[str]) -> Dict:
    m = compute_profile_metrics(texts)
    return {
        "count": len(texts),
        "median_word_count": m.median_word_count,
        "p75_word_count": m.p75_word_count,
        "greeting_rate": round(m.greeting_rate, 4),
        "lowercase_start_rate": round(m.lowercase_start_rate, 4),
        "contraction_rate": round(m.contraction_rate, 4),
        "em_dash_rate": round(m.em_dash_rate, 4),
    }


def _aggregate_rows_metrics(rows: Sequence[Dict], include_judge: bool = False) -> Dict:
    n = max(1, len(rows))
    words = [word_count(str(r["draft"])) for r in rows]
    res: Dict = {
        "email_count": len(rows),
        "hard_pass_rate": round(sum(1 for r in rows if r["hard_passed"]) / n, 4),
        "clean_gate_pass_rate": round(sum(1 for r in rows if r["gate_clean"]) / n, 4),
        "mean_gate_score": round(sum(float(r["score"]) for r in rows) / n, 4),
        "cliche_rate": round(sum(1 for r in rows if r["has_cliche"]) / n, 4),
        "recap_rate": round(sum(1 for r in rows if r["has_recap"]) / n, 4),
        "formal_greeting_rate": round(sum(1 for r in rows if r["has_formal_greeting"]) / n, 4),
        "greeting_rate": round(sum(1 for r in rows if r["has_greeting"]) / n, 4),
        "lowercase_start_rate": round(sum(1 for r in rows if r["starts_lowercase"]) / n, 4),
        "contraction_rate": round(sum(1 for r in rows if r["has_contraction"]) / n, 4),
        "em_dash_rate": round(sum(1 for r in rows if r["has_em_dash"]) / n, 4),
        "median_word_count": _median_int(words),
        "p75_word_count": _p75_int(words),
        "mean_edit_ratio_to_owner": round(sum(float(r["edit_ratio"]) for r in rows) / n, 4),
        "grounding_leak_count": int(sum(int(r["ungrounded_facts"]) for r in rows)),
    }
    if include_judge and all("judge" in r for r in rows):
        issues: Counter = Counter()
        for r in rows:
            iss = str(r["judge"].get("issue") or "none")
            if iss != "none":
                issues[iss] += 1
        res.update(
            {
                "judge_role_ok_rate": round(sum(1 for r in rows if r["judge"]["role_ok"]) / n, 4),
                "judge_mean_intent_score": round(sum(int(r["judge"]["intent_score"]) for r in rows) / n, 3),
                "judge_mean_voice_score": round(sum(int(r["judge"]["voice_score"]) for r in rows) / n, 3),
                "judge_send_ready_rate": round(sum(1 for r in rows if r["judge"]["send_ready"]) / n, 4),
                "judge_top_issues": dict(issues.most_common(6)),
            }
        )
    return res


def _evaluate_loaded_condition(
    name: str,
    model,
    tokenizer,
    eval_items: List[Dict],
    eval_tools: List[Dict],
    default_profile: VoiceProfileMetrics,
    use_voice_card: bool,
) -> Tuple[Dict, List[Dict]]:
    from eval_voice_lora import parse_tool_json

    t0 = time.perf_counter()
    per_row: List[Dict] = []

    for row in eval_items:
        card_text = str(row.get("voice_card_guidance") or "") if use_voice_card else ""
        if card_text:
            system = f"{REAL_MAIL_SYSTEM_PROMPT}\n\n{TRACK1_CARD_RULES}\n\n{card_text}"
        else:
            system = REAL_MAIL_SYSTEM_PROMPT
        profile = (
            _metrics_from_dict(row["voice_card_metrics"])
            if row.get("voice_card_metrics")
            else default_profile
        )
        draft = _generate_with_mlx(model, tokenizer, system, str(row["prompt"]), max_tokens=160)
        ev = gate_evaluate(draft, inbound_text=str(row["inbound"]), profile_metrics=profile)
        codes = {v.code for v in ev.violations}
        has_cliche = bool(
            codes - {"length_inflation", "inbound_recap", "formal_greeting_mismatch", "empty_draft", "word_salad_loop"}
        )
        ungrounded = count_ungrounded_facts(
            draft,
            allowed_sources=(str(row["inbound"]), str(row["spark"]), str(row["owner_reply"])),
        )
        er = normalized_edit_ratio(draft, str(row["owner_reply"]))
        per_row.append(
            {
                "eval_id": row["eval_id"],
                "mode": row["mode"],
                "draft": draft,
                "score": round(ev.score, 3),
                "violations": [v.code for v in ev.violations],
                "edit_ratio": round(er, 4),
                "hard_passed": ev.passed_hard_checks,
                "gate_clean": ev.passed_hard_checks and not ev.violations,
                "has_cliche": has_cliche,
                "has_recap": has_inbound_recap(draft, str(row["inbound"])),
                "has_formal_greeting": has_formal_greeting(draft),
                "has_greeting": detected_greeting(draft) is not None,
                "starts_lowercase": starts_lowercase(draft),
                "has_contraction": has_contraction(draft),
                "has_em_dash": "—" in draft,
                "ungrounded_facts": ungrounded,
            }
        )

    tool_valid_json = 0
    tool_exact_name = 0
    for tool_row in eval_tools:
        raw_out = _generate_with_mlx(model, tokenizer, str(tool_row["system"]), str(tool_row["prompt"]), max_tokens=120)
        parsed = parse_tool_json(raw_out)
        if parsed is not None:
            tool_valid_json += 1
            if parsed["tool"] == tool_row["expected_tool"]:
                tool_exact_name += 1

    n_tools = max(1, len(eval_tools))
    agg = _aggregate_rows_metrics(per_row, include_judge=False)
    agg.update(
        {
            "condition": name,
            "wall_seconds": round(time.perf_counter() - t0, 3),
            "tool_json_valid_rate": round(tool_valid_json / n_tools, 4),
            "tool_exact_name_rate": round(tool_exact_name / n_tools, 4),
        }
    )
    by_mode: Dict[str, Dict] = {}
    for mode_key in ("autonomous", "interactive"):
        mode_rows = [r for r in per_row if r["mode"] == mode_key]
        if mode_rows:
            by_mode[mode_key] = _aggregate_rows_metrics(mode_rows, include_judge=False)
    agg["by_mode"] = by_mode
    return agg, per_row


def _evaluate_real_condition(
    name: str,
    model_path: str,
    adapter_path: Optional[Path],
    eval_items: List[Dict],
    eval_tools: List[Dict],
    default_profile: VoiceProfileMetrics,
    use_voice_card: bool,
) -> Tuple[Dict, List[Dict]]:
    import mlx.core as mx
    import mlx_lm

    if adapter_path is not None:
        model, tokenizer = mlx_lm.load(model_path, adapter_path=str(adapter_path))
    else:
        model, tokenizer = mlx_lm.load(model_path)

    try:
        return _evaluate_loaded_condition(
            name=name,
            model=model,
            tokenizer=tokenizer,
            eval_items=eval_items,
            eval_tools=eval_tools,
            default_profile=default_profile,
            use_voice_card=use_voice_card,
        )
    finally:
        del model
        mx.clear_cache()


def _judge_draft(model, tokenizer, item: Dict, draft: str) -> Dict:
    owner_first = str(item.get("owner_first_name") or "Me").strip() or "Me"
    sender_label = format_sender_label(item)
    turns_block = format_thread_turns(item, owner_first)
    mode = item.get("mode", "interactive")
    intent_block = (
        "Mode: autonomous (no rough note given — evaluate natural handling from the thread alone without inventing private facts)"
        if mode == "autonomous"
        else f"Mode: interactive\nYour rough note:\n{item['spark']}"
    )
    prompt_user = (
        f"Owner: {owner_first}\n"
        f"Sender being replied to: {sender_label}\n"
        f"Thread:\n{clip_at_word_boundary(turns_block, 700)}\n\n"
        f"{intent_block}\n\n"
        f"Owner actual sent reply (gold reference):\n{clip_at_word_boundary(item['owner_reply'], 500)}\n\n"
        f"Candidate draft ({word_count(draft)} words):\n{clip_at_word_boundary(draft, 600)}\n\n"
        "JSON judgment:"
    )
    raw = _generate_with_mlx(model, tokenizer, JUDGE_SYSTEM_PROMPT, prompt_user, max_tokens=110)
    return parse_judge_response(raw)


def _run_blind_judge(
    judge_model,
    judge_tokenizer,
    eval_items: List[Dict],
    cond_names: Sequence[str],
    cond_results: List[Dict],
    rows_by_cond: Dict[str, List[Dict]],
) -> Dict:
    t0 = time.perf_counter()
    results_by_name = {entry["condition"]: entry for entry in cond_results}
    judge_summary: Dict[str, Dict] = {}

    for cname in cond_names:
        rows = rows_by_cond[cname]
        for idx, item in enumerate(eval_items):
            rows[idx]["judge"] = _judge_draft(judge_model, judge_tokenizer, item, str(rows[idx]["draft"]))

        overall_judge = _aggregate_rows_metrics(rows, include_judge=True)
        judge_fields = {
            k: overall_judge[k]
            for k in (
                "judge_role_ok_rate",
                "judge_mean_intent_score",
                "judge_mean_voice_score",
                "judge_send_ready_rate",
                "judge_top_issues",
            )
        }
        cond_by_mode: Dict[str, Dict] = {}
        for mode_key in ("autonomous", "interactive"):
            mode_rows = [r for r in rows if r["mode"] == mode_key]
            if mode_rows:
                cond_by_mode[mode_key] = _aggregate_rows_metrics(mode_rows, include_judge=True)
        results_by_name[cname].update(judge_fields)
        results_by_name[cname]["by_mode"] = cond_by_mode
        judge_summary[cname] = {**judge_fields, "by_mode": cond_by_mode}

    return {
        "wall_seconds": round(time.perf_counter() - t0, 3),
        "conditions": judge_summary,
    }


def _escape_md(text: str) -> str:
    return " ".join(text.split()).replace("|", "\\|")


def _write_private_report(
    report_path: Path,
    summary: Dict,
    eval_items: List[Dict],
    cond_names: Sequence[str],
    rows_by_cond: Dict[str, List[Dict]],
) -> None:
    lines = [
        "# Real Banana Beta Personal Mail Voice Trial",
        "",
        "Generated strictly locally inside gitignored `private/`.",
        "",
        "## Aggregate Comparison",
        "",
        f"```json\n{json.dumps(summary, indent=2, sort_keys=True)}\n```",
        "",
        "## Side-by-Side Held-Out Real Emails",
        "",
    ]

    for idx, item in enumerate(eval_items):
        recipient_domain = item["recipient"].rsplit("@", 1)[-1] if "@" in item.get("recipient", "") else "unknown"
        mode = item.get("mode", "interactive")
        note_tag = f" | {item.get('spark_word_count', 0)}w note" if mode == "interactive" else " | zero-spark"
        lines.append(
            f"### {item['eval_id']} (`{mode}{note_tag}`, `{item['register']}`, {item.get('owner_first_name', 'Me')} -> domain `{recipient_domain}`)"
        )
        lines.append(f"- **Inbound:** {_escape_md(clip_at_word_boundary(item['inbound'], 360))}")
        if mode == "autonomous":
            lines.append("- **Zero-Spark Autonomous Mode:** (no rough note provided)")
        else:
            lines.append(f"- **Your Rough Note ({item.get('spark_word_count', 0)}w):** {_escape_md(item['spark'])}")
        lines.append(f"- **Owner Actual Sent ({word_count(item['owner_reply'])}w):** {_escape_md(item['owner_reply'])}")
        for cname in cond_names:
            row = rows_by_cond[cname][idx]
            viols = ", ".join(row["violations"]) if row["violations"] else "clean"
            judge = row.get("judge") or {}
            judge_note = (
                f"role_ok={str(judge.get('role_ok')).lower()} "
                f"intent={judge.get('intent_score')}/5 "
                f"voice={judge.get('voice_score')}/5 "
                f"send_ready={str(judge.get('send_ready')).lower()} "
                f"issue={judge.get('issue')}"
                if judge
                else "no_judge"
            )
            lines.append(
                f"- **`{cname}` ({word_count(row['draft'])}w, gate={row['score']}, edit={row['edit_ratio']}, {viols} | {judge_note}):** {_escape_md(row['draft'])}"
            )
        lines.append("")

    report_path.write_text("\n".join(lines), encoding="utf-8")


def main() -> None:
    import mlx.core as mx
    import mlx_lm

    parser = argparse.ArgumentParser(description="Run read-only real Banana Beta Mail Voice trial.")
    parser.add_argument("--cache-dir", type=Path, required=True)
    parser.add_argument("--model", required=True)
    parser.add_argument("--spark-model", default=None)
    parser.add_argument("--judge-model", default=None)
    parser.add_argument("--work-dir", type=Path, required=True)
    parser.add_argument("--account-pk", type=int, default=None)
    parser.add_argument("--train-count", type=int, default=80)
    parser.add_argument("--eval-count", type=int, default=20)
    parser.add_argument("--eval-autonomous-count", type=int, default=6)
    parser.add_argument("--eval-interactive-count", type=int, default=14)
    parser.add_argument("--num-layers", type=int, default=8)
    parser.add_argument("--rank", type=int, default=16)
    parser.add_argument("--sft-epochs", type=int, default=2)
    parser.add_argument("--kto-epochs", type=int, default=1)
    parser.add_argument("--kto-lr", type=float, default=2e-5)
    parser.add_argument("--kto-beta", type=float, default=0.05)
    parser.add_argument("--sft-anchor-weight", type=float, default=0.25)
    parser.add_argument("--max-seq-len", type=int, default=512)
    parser.add_argument("--grad-checkpoint", action="store_true")
    parser.add_argument("--no-grad-checkpoint", action="store_false", dest="grad_checkpoint")
    parser.add_argument("--include-gemma-track1", action="store_true")
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--no-tool-replay", action="store_true")
    parser.set_defaults(grad_checkpoint=True)
    args = parser.parse_args()

    spark_model_path = args.spark_model or args.model
    judge_model_path = args.judge_model or spark_model_path
    eval_target_total = max(args.eval_count, args.eval_autonomous_count + args.eval_interactive_count)

    t_start = time.perf_counter()
    extracted_dir = args.work_dir / "extracted"
    tools_dir = args.work_dir / "synthetic_tools"
    adapters_dir = args.work_dir / "adapters"
    args.work_dir.mkdir(parents=True, exist_ok=True)

    extract_eval_budget = max(60, eval_target_total * 3)
    extract_train_budget = args.train_count + max(25, args.train_count // 3)
    extract_summary = extract_from_cache(
        cache_dir=args.cache_dir,
        out_dir=extracted_dir,
        account_pk=args.account_pk,
        train_count=extract_train_budget,
        eval_count=extract_eval_budget,
        min_reply_words=4,
        max_inbound_chars=900,
    )

    generate_dataset(tools_dir, seed=args.seed, include_decoy_exemplar=False)
    eval_tools = load_jsonl_dicts(tools_dir / "eval_tools.jsonl")

    train_raw_all = load_jsonl_dicts(extracted_dir / "train_raw.jsonl")
    eval_raw_all = load_jsonl_dicts(extracted_dir / "eval_raw.jsonl")
    pre_eval_profile = _metrics_from_dict(extract_summary["owner_pre_eval_metrics"])

    t_spark = time.perf_counter()
    spark_model, spark_tokenizer = mlx_lm.load(spark_model_path)
    try:
        eval_raw_kept, eval_bucket_stats = _prepare_candidate_buckets(
            spark_model,
            spark_tokenizer,
            eval_raw_all,
            target_autonomous=args.eval_autonomous_count,
            target_interactive=args.eval_interactive_count,
            total_cap=eval_target_total,
        )
        if not eval_raw_kept:
            raise RuntimeError("No held-out eval pairs passed bucket verification.")
        if len(eval_raw_kept) < eval_target_total:
            used_ids = {r["id"] for r in eval_raw_kept}
            extra_needed = eval_target_total - len(eval_raw_kept)
            remaining = [r for r in eval_raw_all if r["id"] not in used_ids]
            extra_inter, extra_stats = _prepare_candidate_buckets(
                spark_model,
                spark_tokenizer,
                remaining,
                target_autonomous=0,
                target_interactive=extra_needed,
                total_cap=extra_needed,
            )
            eval_raw_kept.extend(extra_inter)
            eval_bucket_stats["interactive_checked"] += extra_stats["interactive_checked"]
            eval_bucket_stats["interactive_passed"] += extra_stats["interactive_passed"]
            eval_bucket_stats["interactive_kept"] += extra_stats["interactive_kept"]
        for idx, item in enumerate(eval_raw_kept):
            item["eval_id"] = f"real-eval-{idx + 1:02d}"

        min_eval_ms = min(int(item["createdAtMillis"]) for item in eval_raw_kept)
        eligible_train = [item for item in train_raw_all if int(item["createdAtMillis"]) < min_eval_ms]
        train_raw_kept, train_bucket_stats = _prepare_candidate_buckets(
            spark_model,
            spark_tokenizer,
            eligible_train,
            target_autonomous=None,
            target_interactive=None,
            total_cap=args.train_count,
        )
        if not train_raw_kept:
            raise RuntimeError("No training pairs passed bucket verification.")
        for idx, item in enumerate(train_raw_kept):
            item["train_id"] = f"real-train-{idx + 1:03d}"
    finally:
        del spark_model
        mx.clear_cache()
    spark_seconds = round(time.perf_counter() - t_spark, 3)

    write_jsonl(extracted_dir / "eval_raw.jsonl", eval_raw_kept)
    write_jsonl(extracted_dir / "train_raw.jsonl", train_raw_kept)

    inter_checked = eval_bucket_stats["interactive_checked"] + train_bucket_stats["interactive_checked"]
    inter_passed = eval_bucket_stats["interactive_passed"] + train_bucket_stats["interactive_passed"]
    spark_fidelity_pass_rate = round(inter_passed / max(1, inter_checked), 4)
    combined_fails = Counter(eval_bucket_stats["fail_reasons"]) + Counter(train_bucket_stats["fail_reasons"])

    eval_items: List[Dict] = []
    for item in eval_raw_kept:
        prompt = build_mail_user_prompt(item, item["spark"], mode=item["mode"])
        eval_items.append(
            {
                "eval_id": item["eval_id"],
                "mode": item["mode"],
                "register": item["register"],
                "recipient": item["recipient"],
                "sender_name": item.get("sender_name", ""),
                "sender_email": item.get("sender_email", item["recipient"]),
                "owner_first_name": item.get("owner_first_name", "Me"),
                "subject": item.get("subject", ""),
                "thread_messages": item.get("thread_messages", []),
                "inbound": item["inbound"],
                "spark": item["spark"],
                "spark_word_count": item["spark_word_count"],
                "prompt": prompt,
                "system": REAL_MAIL_SYSTEM_PROMPT,
                "owner_reply": item["reply"],
                "voice_card_guidance": item.get("voice_card_guidance", ""),
                "voice_card_metrics": item.get("voice_card_metrics"),
            }
        )

    t_mine = time.perf_counter()
    base_model, base_tokenizer = mlx_lm.load(args.model)
    sft_records: List[Dict] = []
    kto_records: List[Dict] = []
    try:
        for item in train_raw_kept:
            prompt = build_mail_user_prompt(item, item["spark"], mode=item["mode"])
            age_days = max(0.0, (min_eval_ms - int(item["createdAtMillis"])) / 86_400_000.0)
            weight = round(math.pow(0.5, age_days / 180.0), 6)
            sft_records.append(
                {
                    "createdAtMillis": item["createdAtMillis"],
                    "mode": item["mode"],
                    "prompt": prompt,
                    "completion": item["reply"],
                    "register": item["register"],
                    "system": REAL_MAIL_SYSTEM_PROMPT,
                    "weight": weight,
                }
            )

            base_draft = _generate_with_mlx(
                base_model,
                base_tokenizer,
                REAL_MAIL_SYSTEM_PROMPT,
                prompt,
                max_tokens=160,
            )
            ev = gate_evaluate(base_draft, inbound_text=item["inbound"], profile_metrics=pre_eval_profile)
            er = normalized_edit_ratio(base_draft, item["reply"])
            len_bloat = word_count(base_draft) > max(word_count(item["reply"]) * 2, pre_eval_profile.p75_word_count)
            case_mismatch = (
                pre_eval_profile.lowercase_start_rate >= 0.65
                and starts_lowercase(item["reply"])
                and not starts_lowercase(base_draft)
            )
            ungrounded = count_ungrounded_facts(
                base_draft,
                allowed_sources=(item["inbound"], item["spark"], item["reply"]),
            ) > 0
            if er <= 0.15 and ev.passed_hard_checks and not ev.violations and not ungrounded:
                kto_records.append(
                    {
                        "createdAtMillis": item["createdAtMillis"],
                        "prompt": prompt,
                        "completion": base_draft,
                        "desirable": True,
                        "register": item["register"],
                        "source": "sentUnchanged",
                        "system": REAL_MAIL_SYSTEM_PROMPT,
                        "weight": weight,
                    }
                )
            elif er > 0.35 or (not ev.passed_hard_checks) or bool(ev.violations) or len_bloat or case_mismatch or ungrounded:
                kto_records.append(
                    {
                        "createdAtMillis": item["createdAtMillis"],
                        "prompt": prompt,
                        "completion": base_draft,
                        "desirable": False,
                        "register": item["register"],
                        "source": "on_policy_base_draft",
                        "system": REAL_MAIL_SYSTEM_PROMPT,
                        "weight": weight,
                    }
                )
                kto_records.append(
                    {
                        "createdAtMillis": item["createdAtMillis"],
                        "prompt": prompt,
                        "completion": item["reply"],
                        "desirable": True,
                        "register": item["register"],
                        "source": "owner_sent",
                        "system": REAL_MAIL_SYSTEM_PROMPT,
                        "weight": weight,
                    }
                )
            else:
                kto_records.append(
                    {
                        "createdAtMillis": item["createdAtMillis"],
                        "prompt": prompt,
                        "completion": item["reply"],
                        "desirable": True,
                        "register": item["register"],
                        "source": "moderately_edited_final",
                        "system": REAL_MAIL_SYSTEM_PROMPT,
                        "weight": round(weight * 0.75, 6),
                    }
                )
    finally:
        del base_model
        mx.clear_cache()
    mining_seconds = round(time.perf_counter() - t_mine, 3)

    rng = random.Random(args.seed)
    rng.shuffle(sft_records)
    rng.shuffle(kto_records)

    sft_path = args.work_dir / "sft_train.jsonl"
    kto_path = args.work_dir / "kto_train.jsonl"
    eval_path = args.work_dir / "eval_emails.jsonl"
    write_jsonl(sft_path, sft_records)
    write_jsonl(kto_path, kto_records)
    write_jsonl(eval_path, eval_items)

    train_cmd = [
        sys.executable,
        str(Path(__file__).resolve().parent / "train_voice_lora.py"),
        "--model",
        args.model,
        "--sft-data",
        str(sft_path),
        "--kto-data",
        str(kto_path),
        "--output-dir",
        str(adapters_dir),
        "--num-layers",
        str(args.num_layers),
        "--rank",
        str(args.rank),
        "--sft-epochs",
        str(args.sft_epochs),
        "--kto-epochs",
        str(args.kto_epochs),
        "--kto-lr",
        str(args.kto_lr),
        "--kto-beta",
        str(args.kto_beta),
        "--sft-anchor-weight",
        str(args.sft_anchor_weight),
        "--max-seq-len",
        str(args.max_seq_len),
        "--seed",
        str(args.seed),
    ]
    if args.grad_checkpoint:
        train_cmd.append("--grad-checkpoint")
    if not args.no_tool_replay:
        train_cmd.extend(["--tool-replay", str(tools_dir / "tool_replay.jsonl")])
    subprocess.run(train_cmd, check=True)
    train_metrics = json.loads((adapters_dir / "metrics.json").read_text(encoding="utf-8"))

    eval_specs_4b = [
        ("base_zero_shot", None, False),
        ("track1_voice_card", None, True),
        ("phase2_sft_lora", adapters_dir / "sft_adapter", False),
        ("phase2_sft_kto_lora", adapters_dir / "kto_adapter", False),
    ]
    cond_names: List[str] = [c for c, _, _ in eval_specs_4b]
    cond_results: List[Dict] = []
    rows_by_cond: Dict[str, List[Dict]] = {}
    for cname, adapter_dir, use_card in eval_specs_4b:
        agg, rows = _evaluate_real_condition(
            cname,
            model_path=args.model,
            adapter_path=adapter_dir,
            eval_items=eval_items,
            eval_tools=eval_tools,
            default_profile=pre_eval_profile,
            use_voice_card=use_card,
        )
        cond_results.append(agg)
        rows_by_cond[cname] = rows

    if args.include_gemma_track1 and spark_model_path != judge_model_path:
        agg_g, rows_g = _evaluate_real_condition(
            "gemma26b_track1",
            model_path=spark_model_path,
            adapter_path=None,
            eval_items=eval_items,
            eval_tools=eval_tools,
            default_profile=pre_eval_profile,
            use_voice_card=True,
        )
        cond_names.append("gemma26b_track1")
        cond_results.append(agg_g)
        rows_by_cond["gemma26b_track1"] = rows_g

    judge_model, judge_tokenizer = mlx_lm.load(judge_model_path)
    try:
        if args.include_gemma_track1 and spark_model_path == judge_model_path:
            agg_g, rows_g = _evaluate_loaded_condition(
                "gemma26b_track1",
                model=judge_model,
                tokenizer=judge_tokenizer,
                eval_items=eval_items,
                eval_tools=eval_tools,
                default_profile=pre_eval_profile,
                use_voice_card=True,
            )
            cond_names.append("gemma26b_track1")
            cond_results.append(agg_g)
            rows_by_cond["gemma26b_track1"] = rows_g

        judge_summary = _run_blind_judge(
            judge_model,
            judge_tokenizer,
            eval_items=eval_items,
            cond_names=cond_names,
            cond_results=cond_results,
            rows_by_cond=rows_by_cond,
        )
    finally:
        del judge_model
        mx.clear_cache()

    eval_auto_n = sum(1 for item in eval_items if item["mode"] == "autonomous")
    eval_inter_n = sum(1 for item in eval_items if item["mode"] == "interactive")
    train_auto_n = sum(1 for item in train_raw_kept if item["mode"] == "autonomous")
    train_inter_n = sum(1 for item in train_raw_kept if item["mode"] == "interactive")
    inter_spark_words = [int(item["spark_word_count"]) for item in eval_items + train_raw_kept if item["mode"] == "interactive"]

    kto_pos = sum(1 for r in kto_records if r["desirable"])
    kto_neg = len(kto_records) - kto_pos
    summary = {
        "account_pk": extract_summary["account_pk"],
        "owner_first_name": extract_summary.get("owner_first_name", "Me"),
        "model": args.model,
        "spark_model": spark_model_path,
        "judge_model": judge_model_path,
        "train_count": len(sft_records),
        "eval_count": len(eval_items),
        "mode_counts": {
            "eval_autonomous": eval_auto_n,
            "eval_interactive": eval_inter_n,
            "train_autonomous": train_auto_n,
            "train_interactive": train_inter_n,
        },
        "median_interactive_spark_words": _median_int(inter_spark_words),
        "kto_positive_count": kto_pos,
        "kto_negative_count": kto_neg,
        "spark_fidelity_pass_rate": spark_fidelity_pass_rate,
        "spark_fidelity": {
            "eval_stats": eval_bucket_stats,
            "train_stats": train_bucket_stats,
            "interactive_checked": inter_checked,
            "interactive_passed": inter_passed,
            "pass_rate": spark_fidelity_pass_rate,
            "fail_reasons": dict(combined_fails.most_common(10)),
        },
        "spark_extraction_seconds": spark_seconds,
        "negative_mining_seconds": mining_seconds,
        "total_wall_seconds": round(time.perf_counter() - t_start, 3),
        "training": {
            "peak_gpu_gb": train_metrics["peak_gpu_gb"],
            "grad_checkpoint": train_metrics.get("grad_checkpoint", False),
            "kto_lr": args.kto_lr,
            "kto_beta": args.kto_beta,
            "sft_anchor_weight": args.sft_anchor_weight,
            "max_seq_len": args.max_seq_len,
            "trainable_params": train_metrics["trainable_params"],
            "sft_wall_seconds": train_metrics["sft"]["wall_seconds"],
            "sft_initial_loss": train_metrics["sft"]["initial_loss"],
            "sft_final_loss": train_metrics["sft"]["final_loss"],
            "ref_logp_pass_seconds": train_metrics["ref_logp_pass_seconds"],
            "kto_wall_seconds": train_metrics["kto"]["wall_seconds"],
            "kto_initial_loss": train_metrics["kto"]["initial_loss"],
            "kto_final_loss": train_metrics["kto"]["final_loss"],
            "z0_history": train_metrics["kto"].get("z0_history", []),
        },
        "owner_held_out_style": _style_summary([item["owner_reply"] for item in eval_items]),
        "owner_pre_eval_metrics": extract_summary["owner_pre_eval_metrics"],
        "judge": judge_summary,
        "results": cond_results,
    }
    raw_eval_outputs: Dict[str, Dict] = {}
    for idx, item in enumerate(eval_items):
        eid = str(item["eval_id"])
        entry: Dict = {
            cname: str(rows_by_cond[cname][idx]["draft"])
            for cname in cond_names
        }
        entry["_judge"] = {
            cname: rows_by_cond[cname][idx].get("judge", {})
            for cname in cond_names
        }
        raw_eval_outputs[eid] = entry

    (args.work_dir / "eval_outputs.json").write_text(
        json.dumps(raw_eval_outputs, indent=2, sort_keys=True),
        encoding="utf-8",
    )
    (args.work_dir / "summary.json").write_text(
        json.dumps(summary, indent=2, sort_keys=True),
        encoding="utf-8",
    )
    _write_private_report(args.work_dir / "report.md", summary, eval_items, cond_names, rows_by_cond)
    print(json.dumps(summary, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
