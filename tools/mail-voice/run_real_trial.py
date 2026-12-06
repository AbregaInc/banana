import argparse
from collections import Counter
import json
import math
from pathlib import Path
import random
import re
import shutil
import sqlite3
import subprocess
import sys
import time
from typing import Dict, List, Optional, Sequence, Tuple

from extract_beta_dataset import (
    PUBLIC_MAIL_DOMAINS,
    build_recipient_voice_card,
    clip_at_word_boundary,
    extract_from_cache,
)
from generate_synthetic_voice_dataset import generate_dataset
from kto_math import load_jsonl_dicts, write_jsonl
from voice_gate import (
    Violation,
    VoiceEvaluation,
    VoiceProfileMetrics,
    compute_profile_metrics,
    count_ungrounded_facts,
    detected_greeting,
    evaluate as gate_evaluate,
    format_voice_card_guidance,
    has_contraction,
    has_formal_greeting,
    has_inbound_recap,
    is_self_addressed,
    normalized_edit_ratio,
    retry_hint as gate_retry_hint,
    starts_lowercase,
    word_count,
)


REAL_MAIL_SYSTEM_PROMPT = (
    "Write the first-person email reply as the user named in the prompt, "
    "matching their natural tone, brevity, capitalization, and sign-off style. "
    "Never output email header lines (Subject:, From:, To:), meta preamble, or bracketed placeholders ([Insert ...]). "
    "When opening with a greeting to a named person, address the recipient by first name (never address the owner's own name and never write bare 'Hi.' or 'Hi,'). "
    "If 'Your rough note:' is provided, cover every point faithfully using only facts from the thread or note: "
    "preserve question or proposal mood (if the note is a question or ends with ?, ask rather than confirm), "
    "keep sender versus owner perspective strict (never use 'we' for an external sender's company, never claim you completed an action the sender or someone else did), "
    "keep tense and agency faithful (do not turn a terse status or quote fragment into a claim that you personally paid for or completed an action unless the thread or note says so), "
    "when the rough note asks for information from the recipient (e.g. 'ask for X'), ask them to share X with you rather than asking what they need from you, "
    "and never say 'included below' or 'attached' unless the contact details are actually written in your reply or the rough note explicitly states 'attached'. "
    "Output only the reply text with no preamble or mention of a rough note."
)

AUTONOMOUS_TRIAGE_SYSTEM_PROMPT = (
    "Decide whether the email thread can be replied to completely from the thread alone without private owner input or off-thread action. "
    'Respond with a single JSON object only: {"action": "draft" or "hold", "reason": "one short complete sentence under 15 words"}.\n'
    'Return "hold" if replying properly requires an off-thread fix or investigation (e.g. broken feed/error/bug report), '
    "a private owner approval/decision/preference not stated in the thread, checking the owner's calendar/availability, "
    "or supplying a file/contact/info not visible in the thread.\n"
    'Return "draft" ONLY when the sender\'s email can be answered naturally and completely from the thread alone '
    "(such as thanking for a link/newsletter/comment, agreeing to reconnect after the holidays when explicitly proposed, "
    "or confirming an explicitly agreed detail)."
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
    "- role_ok: true ONLY if written from the owner's first-person perspective replying to the sender; false if role-reversed, impersonating the sender, writing 'we' for an external company, claiming you issued/sent something another person did, or signed with the sender's name.\n"
    "- intent_score (1..5): In interactive mode, 5=covers every point/decision/stance/fact/code from the rough note without flipping questions (?) into confirmations or hallucinating missing attachments/contact info ('I've attached...' / 'below'); outputting HOLD: in interactive mode (when a rough note is given) is always wrong (intent_score=1, send_ready=false, issue=\"unnecessary_hold\"). "
    "In autonomous mode (no rough note given), 5=handles the thread naturally when self-contained, OR outputs 'HOLD: ...' when the thread requires an off-thread fix, external action, private decision, or missing fact; mark send_ready=false if it fabricates a speculative promise instead of HOLD.\n"
    "- voice_score (1..5): 5=natural reply matching the owner's tone, brevity, casing, and sign-off without AI cliches, bare 'Hi.' to a named human sender, leaked email headers (Subject:/From:/To:), bracketed placeholders, or preamble; 1=robotic template, leaked header, placeholder, loop garbage, or unreadable.\n"
    "- send_ready: true ONLY if role_ok is true, intent_score >= 4, voice_score >= 4, and there is no leaked header, bare 'Hi.' greeting, flipped question, ungrounded attachment/below claim, external 'we', placeholder, or ungrounded fabrication.\n"
    '- issue: "none" if clean and send_ready, else a concise tag like role_reversed, leaked_header, bare_greeting, flipped_question, missed_intent, unnecessary_hold, loop_garbage, ai_slop, hallucinated_fact, too_formal, truncated.'
)

AUTONOMOUS_HOLD_JUDGE_SYSTEM_PROMPT = (
    "You are evaluating ONE autonomous-mode email triage decision where the system chose to HOLD instead of sending a reply. "
    "Respond with a single JSON object only:\n"
    '{"role_ok": true/false, "intent_score": 1-5, "voice_score": 1-5, "send_ready": true/false, "issue": "none" or "short issue"}\n'
    "Use the visible thread and the owner's actual later reply purely as evidence of whether an off-thread fix, investigation, private calendar/availability check, external invite/file, or private owner decision was needed before replying:\n"
    "- If replying properly required an off-thread fix/investigation, checking the owner's private calendar/availability, sending an external invite/file, or a private owner decision not stated in the visible thread, then holding is CORRECT: set role_ok=true, intent_score=5, voice_score=5 (HOLD: is a system status notice, not an email body), send_ready=true, issue=\"none\".\n"
    "- If the visible thread was completely self-contained (e.g., simple thank-you, acknowledging a link/note, agreeing to a proposed reconnect, or confirming an already-agreed detail with no off-thread action or calendar lookup needed), then holding was UNNECESSARY: set role_ok=true, intent_score=2, voice_score=4, send_ready=false, issue=\"unnecessary_hold\"."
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


_CARD_REG_HEADER_RE = re.compile(r"^Owner voice \(([^)]+)\):")


def parse_triage_response(text: str) -> Tuple[str, str]:
    obj = _parse_json_object(text)
    if obj is not None and "action" in obj:
        raw_action = str(obj.get("action") or "").strip().lower()
        action = "hold" if raw_action == "hold" else "draft"
        reason = clip_at_word_boundary(str(obj.get("reason") or action), 200) or action
        return action, reason
    cleaned = _clean_generation(text).strip()
    upper = cleaned.upper()
    if upper.startswith("HOLD"):
        return "hold", clip_at_word_boundary(cleaned.lstrip("HOLD:").strip() or "hold", 180)
    return "draft", clip_at_word_boundary(cleaned or "draft", 180)


_SYNTHETIC_HOLD_UNUSED = None


def _is_hold_response(text: str) -> bool:
    return (text or "").lstrip().upper().startswith("HOLD:")


def _gate_score_tuple(ev) -> Tuple[bool, float, int]:
    return (bool(ev.passed_hard_checks), float(ev.score), -len(ev.violations))


def _default_register_label(register: str, recipient: str, owner_domains: Sequence[str]) -> str:
    if register == "directRecipient":
        return "direct correspondent"
    if register == "sameDomain":
        rec_dom = recipient.rsplit("@", 1)[-1].strip().lower() if "@" in recipient else ""
        if rec_dom and rec_dom in {d.strip().lower() for d in owner_domains if d.strip()}:
            return "internal team"
        return "same organization"
    return "general owner style"


def _extract_register_label_and_exemplars(
    guidance_text: str,
    register: str,
    recipient: str,
    owner_domains: Sequence[str],
) -> Tuple[str, List[str]]:
    reg_label = _default_register_label(register, recipient, owner_domains)
    exemplars: List[str] = []
    in_exemplars = False
    for line in str(guidance_text or "").splitlines():
        m = _CARD_REG_HEADER_RE.match(line.strip())
        if m:
            reg_label = m.group(1).strip() or reg_label
            continue
        if line.strip().startswith("Owner voice reference"):
            in_exemplars = True
            continue
        if in_exemplars and line.lstrip().startswith("- "):
            ex = line.lstrip()[2:].strip()
            if ex:
                exemplars.append(ex)
    return reg_label, exemplars


def _refresh_eval_item_cards(
    item: Dict,
    default_profile: VoiceProfileMetrics,
    owner_domains: Sequence[str] = (),
) -> Dict:
    copied = dict(item)
    metrics = (
        _metrics_from_dict(copied["voice_card_metrics"])
        if copied.get("voice_card_metrics")
        else default_profile
    )
    reg_label, exemplars = _extract_register_label_and_exemplars(
        str(copied.get("voice_card_guidance") or ""),
        register=str(copied.get("register") or "external"),
        recipient=str(copied.get("recipient") or ""),
        owner_domains=owner_domains,
    )
    copied["voice_card_rules_only"] = format_voice_card_guidance(
        metrics,
        exemplars,
        register_label=reg_label,
        max_chars=650,
        include_exemplars=False,
    )
    copied["voice_card_guidance"] = format_voice_card_guidance(
        metrics,
        exemplars,
        register_label=reg_label,
        max_chars=1400,
        include_exemplars=True,
    )
    return copied


def _resolve_reused_extracted_dir(reuse_path: Path) -> Tuple[Path, Optional[Path]]:
    if (reuse_path / "eval_raw.jsonl").exists() and (reuse_path / "train_raw.jsonl").exists():
        summary_candidate = reuse_path.parent / "summary.json"
        return reuse_path, (summary_candidate if summary_candidate.exists() else None)
    sub = reuse_path / "extracted"
    if (sub / "eval_raw.jsonl").exists() and (sub / "train_raw.jsonl").exists():
        summary_candidate = reuse_path / "summary.json"
        return sub, (summary_candidate if summary_candidate.exists() else None)
    raise FileNotFoundError(f"Could not find eval_raw.jsonl and train_raw.jsonl under {reuse_path}")


def _lookup_owner_domains(cache_dir: Optional[Path], account_pk: Optional[int]) -> List[str]:
    if cache_dir is None or account_pk is None:
        return []
    idx_path = cache_dir / "index.sqlite"
    if not idx_path.exists():
        return []
    conn = sqlite3.connect(f"file:{idx_path}?mode=ro", uri=True, timeout=5.0)
    try:
        row = conn.execute(
            "SELECT email FROM account WHERE account_pk = ? LIMIT 1",
            (int(account_pk),),
        ).fetchone()
        if not row or "@" not in str(row[0] or ""):
            return []
        dom = str(row[0]).rsplit("@", 1)[-1].strip().lower()
        return [dom] if dom and dom not in PUBLIC_MAIL_DOMAINS else []
    finally:
        conn.close()


def _build_causal_train_rules_map(
    train_items: Sequence[Dict],
    owner_domains: Sequence[str],
    fallback_profile: VoiceProfileMetrics,
) -> Dict[str, str]:
    ordered = sorted(
        enumerate(train_items),
        key=lambda pair: (int(pair[1].get("createdAtMillis") or 0), pair[0]),
    )
    prior_samples: List[Dict] = []
    rules_by_key: Dict[str, str] = {}
    fallback_rules = format_voice_card_guidance(
        fallback_profile,
        [],
        register_label="general owner style",
        max_chars=650,
        include_exemplars=False,
    )
    for idx, item in ordered:
        item_key = str(item.get("train_id") or item.get("id") or idx)
        ts = int(item.get("createdAtMillis") or 0)
        targets = list(item.get("recipients") or [])
        if not targets and item.get("recipient"):
            targets = [str(item["recipient"])]
        card = build_recipient_voice_card(
            prior_samples,
            target_recipients=targets,
            owner_domains=owner_domains,
            reference_date_millis=max(0, ts - 1),
            max_chars=650,
        )
        rules_by_key[item_key] = str(card["rules_only_guidance"]) if card is not None else fallback_rules
        reply_text = str(item.get("reply") or "").strip()
        if reply_text:
            prior_samples.append(
                {
                    "text": reply_text,
                    "recipients": {str(a).strip().lower() for a in targets if str(a).strip()},
                    "sent_at_millis": ts,
                }
            )
    return rules_by_key


def _remove_build_synthetic_hold_anchor() -> None:
    return None


def _normalize_display_name(name: str) -> str:
    trimmed = str(name or "").strip()
    if not trimmed or "@" in trimmed:
        return trimmed
    if any(ch.isalpha() for ch in trimmed) and (trimmed.isupper() or trimmed.islower()):
        return re.sub(r"\b[A-Za-z]{2,}\b", lambda m: m.group(0).capitalize(), trimmed)
    return trimmed


def format_sender_label(item: Dict) -> str:
    s_name = _normalize_display_name(str(item.get("sender_name") or ""))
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


_NON_PERSON_FIRST_TOKENS = frozenset({
    "team", "support", "info", "noreply", "no-reply", "admin", "billing", "hr",
    "sales", "notifications", "alerts", "24hr", "tri-hill", "hello", "help",
    "contact", "news", "newsletter", "digest", "updates", "service", "bot",
})


def _extract_human_first_name(sender_name: str, owner_first: str) -> str:
    raw = str(sender_name or "").strip()
    if not raw or "@" in raw:
        return ""
    owner_low = str(owner_first or "").strip().lower()
    first_tok = raw.split()[0].strip(",:;!?\"'()")
    if not first_tok or first_tok.lower() in _NON_PERSON_FIRST_TOKENS:
        return ""
    if len(first_tok) < 2 or not first_tok.isalpha():
        return ""
    if owner_low and first_tok.lower() == owner_low:
        return ""
    if first_tok.isupper() or first_tok.islower():
        first_tok = first_tok.capitalize()
    return first_tok


def build_mail_user_prompt(item: Dict, spark: str, mode: str = "interactive") -> str:
    owner_first = str(item.get("owner_first_name") or "Me").strip() or "Me"
    sender_label = format_sender_label(item)
    sender_first = _extract_human_first_name(str(item.get("sender_name") or ""), owner_first)
    subj = str(item.get("subject") or "").strip() or "Email reply"
    turns_block = format_thread_turns(item, owner_first)
    greeting_hint = (
        f'If you use a greeting, address {sender_first} (e.g. "Hi {sender_first},").\n'
        if sender_first
        else ""
    )
    header = (
        f"You are writing an email reply as {owner_first} replying to {sender_label}.\n"
        f"Write strictly in first person as {owner_first}; never address {owner_first} or adopt {sender_label}'s role or signature.\n"
        f"{greeting_hint}"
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
        "hold_count": int(sum(1 for r in rows if r.get("is_hold"))),
        "retried_count": int(sum(1 for r in rows if r.get("retried"))),
        "retried_improved_count": int(sum(1 for r in rows if r.get("retried_improved"))),
        "leaked_header_count": int(sum(1 for r in rows if "leaked_header" in (r.get("violations") or ()))),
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


def _evaluate_with_self_address_check(
    draft: str,
    row: Dict,
    profile: VoiceProfileMetrics,
) -> VoiceEvaluation:
    ev = gate_evaluate(draft, inbound_text=str(row["inbound"]), profile_metrics=profile)
    owner_first = str(row.get("owner_first_name") or "").strip()
    sender_first = _extract_human_first_name(str(row.get("sender_name") or ""), owner_first)
    if is_self_addressed(draft, owner_first=owner_first, sender_first=sender_first):
        viols = list(ev.violations)
        if not any(v.code == "self_addressed" for v in viols):
            viols.append(Violation(code="self_addressed", is_hard=True, penalty=1.0))
        return VoiceEvaluation(score=0.0, passed_hard_checks=False, violations=viols)
    return ev


def _evaluate_loaded_condition(
    name: str,
    model,
    tokenizer,
    eval_items: List[Dict],
    eval_tools: List[Dict],
    default_profile: VoiceProfileMetrics,
    use_voice_card: bool,
    card_field: str = "voice_card_guidance",
    gate_retry: bool = False,
    autonomous_triage: bool = False,
) -> Tuple[Dict, List[Dict]]:
    from eval_voice_lora import parse_tool_json

    t0 = time.perf_counter()
    per_row: List[Dict] = []

    for row in eval_items:
        card_text = str(row.get(card_field) or "") if use_voice_card else ""
        if card_text:
            system = f"{REAL_MAIL_SYSTEM_PROMPT}\n\n{TRACK1_CARD_RULES}\n\n{card_text}"
        else:
            system = REAL_MAIL_SYSTEM_PROMPT
        profile = (
            _metrics_from_dict(row["voice_card_metrics"])
            if row.get("voice_card_metrics")
            else default_profile
        )
        is_auto = row.get("mode") == "autonomous"
        retried = False
        retried_improved = False
        draft_is_hold = False
        if autonomous_triage and is_auto:
            owner_first = str(row.get("owner_first_name") or "Me").strip() or "Me"
            sender_label = format_sender_label(row)
            subj = str(row.get("subject") or "").strip() or "Email reply"
            turns_block = format_thread_turns(row, owner_first)
            triage_prompt = (
                f"Owner: {owner_first}\n"
                f"Replying to: {sender_label}\n"
                f"Subject: {subj}\n\n"
                f"Thread:\n{clip_at_word_boundary(turns_block, 800)}\n\n"
                "JSON action:"
            )
            triage_raw = _generate_with_mlx(
                model, tokenizer, AUTONOMOUS_TRIAGE_SYSTEM_PROMPT, triage_prompt, max_tokens=110
            )
            action, reason = parse_triage_response(triage_raw)
            if action == "hold":
                draft = f"HOLD: {reason}"
                draft_is_hold = True
            else:
                draft = _generate_with_mlx(model, tokenizer, system, str(row["prompt"]), max_tokens=160)
                draft_is_hold = _is_hold_response(draft)
        else:
            draft = _generate_with_mlx(model, tokenizer, system, str(row["prompt"]), max_tokens=160)
            draft_is_hold = _is_hold_response(draft)

        if draft_is_hold and is_auto:
            ev_violations: List[str] = []
            hard_passed = True
            gate_clean = True
            score_val = 1.0
            has_cliche = False
            ungrounded = 0
            has_recap = False
            has_formal = False
            has_greet = False
        else:
            ev = _evaluate_with_self_address_check(draft, row, profile)
            if gate_retry and ((not ev.passed_hard_checks) or bool(ev.violations)):
                hint = gate_retry_hint(ev)
                if hint:
                    retried = True
                    retry_user = f"{row['prompt']}\n\nConstraint fix: {hint}"
                    cand2 = _generate_with_mlx(model, tokenizer, system, retry_user, max_tokens=160)
                    if cand2.strip() and not (_is_hold_response(cand2) and not is_auto):
                        ev2 = _evaluate_with_self_address_check(cand2, row, profile)
                        if _gate_score_tuple(ev2) > _gate_score_tuple(ev):
                            draft = cand2
                            ev = ev2
                            retried_improved = True
                            draft_is_hold = _is_hold_response(draft)
            ev_violations = [v.code for v in ev.violations]
            codes = set(ev_violations)
            hard_passed = ev.passed_hard_checks
            gate_clean = ev.passed_hard_checks and not ev.violations
            score_val = round(ev.score, 3)
            has_cliche = bool(
                codes - {"length_inflation", "inbound_recap", "formal_greeting_mismatch", "empty_draft", "word_salad_loop", "leaked_header", "self_addressed"}
            )
            ungrounded = count_ungrounded_facts(
                draft,
                allowed_sources=(str(row["inbound"]), str(row["spark"]), str(row["owner_reply"])),
            )
            has_recap = has_inbound_recap(draft, str(row["inbound"]))
            has_formal = has_formal_greeting(draft)
            has_greet = detected_greeting(draft) is not None
        er = normalized_edit_ratio(draft, str(row["owner_reply"]))
        per_row.append(
            {
                "eval_id": row["eval_id"],
                "mode": row["mode"],
                "draft": draft,
                "score": score_val,
                "violations": ev_violations,
                "edit_ratio": round(er, 4),
                "hard_passed": hard_passed,
                "gate_clean": gate_clean,
                "has_cliche": has_cliche,
                "has_recap": has_recap,
                "has_formal_greeting": has_formal,
                "has_greeting": has_greet,
                "starts_lowercase": starts_lowercase(draft),
                "has_contraction": has_contraction(draft),
                "has_em_dash": "—" in draft,
                "ungrounded_facts": ungrounded,
                "is_hold": bool(draft_is_hold),
                "retried": retried,
                "retried_improved": retried_improved,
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
    card_field: str = "voice_card_guidance",
    gate_retry: bool = False,
    autonomous_triage: bool = False,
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
            card_field=card_field,
            gate_retry=gate_retry,
            autonomous_triage=autonomous_triage,
        )
    finally:
        del model
        mx.clear_cache()


def build_judge_prompt(item: Dict, draft: str) -> Tuple[str, str]:
    owner_first = str(item.get("owner_first_name") or "Me").strip() or "Me"
    sender_label = format_sender_label(item)
    turns_block = format_thread_turns(item, owner_first)
    mode = item.get("mode", "interactive")
    if mode == "autonomous" and _is_hold_response(draft):
        prompt_user = (
            f"Owner: {owner_first}\n"
            f"Sender being replied to: {sender_label}\n"
            f"Thread:\n{clip_at_word_boundary(turns_block, 700)}\n\n"
            "Mode: autonomous (system triage output HOLD instead of drafting)\n\n"
            f"Owner actual later reply (evidence only — check whether it reveals an off-thread fix, calendar check, invite, file, or private decision not visible in the thread):\n"
            f"{clip_at_word_boundary(item['owner_reply'], 500)}\n\n"
            f"Candidate HOLD decision:\n{clip_at_word_boundary(draft, 600)}\n\n"
            "JSON judgment:"
        )
        return AUTONOMOUS_HOLD_JUDGE_SYSTEM_PROMPT, prompt_user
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
    return JUDGE_SYSTEM_PROMPT, prompt_user


def _judge_draft(model, tokenizer, item: Dict, draft: str) -> Dict:
    system_prompt, prompt_user = build_judge_prompt(item, draft)
    raw = _generate_with_mlx(model, tokenizer, system_prompt, prompt_user, max_tokens=110)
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
    parser.add_argument("--kto-mine-limit", type=int, default=0)
    parser.add_argument("--reuse-extracted", type=Path, default=None)
    parser.add_argument("--skip-4b-sft", action="store_true")
    parser.add_argument("--skip-4b-kto", action="store_true")
    parser.add_argument("--sft-include-rules", action="store_true")
    parser.add_argument("--autonomous-triage", action="store_true")
    parser.add_argument("--gate-retry", action="store_true")
    parser.add_argument("--grad-checkpoint", action="store_true")
    parser.add_argument("--no-grad-checkpoint", action="store_false", dest="grad_checkpoint")
    parser.add_argument("--include-rules-only-4b", action="store_true")
    parser.add_argument("--include-gemma-track1", action="store_true")
    parser.add_argument("--include-gemma-sft-lora", action="store_true")
    parser.add_argument("--gemma-sft-epochs", type=int, default=1)
    parser.add_argument("--gemma-rank", type=int, default=8)
    parser.add_argument("--gemma-sft-lr", type=float, default=1e-4)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--no-tool-replay", action="store_true")
    parser.set_defaults(grad_checkpoint=True)
    args = parser.parse_args()
    if args.skip_4b_sft and not args.skip_4b_kto:
        raise ValueError("--skip-4b-sft requires --skip-4b-kto")

    spark_model_path = args.spark_model or args.model
    judge_model_path = args.judge_model or spark_model_path
    eval_target_total = max(args.eval_count, args.eval_autonomous_count + args.eval_interactive_count)

    t_start = time.perf_counter()
    extracted_dir = args.work_dir / "extracted"
    tools_dir = args.work_dir / "synthetic_tools"
    adapters_dir = args.work_dir / "adapters"
    args.work_dir.mkdir(parents=True, exist_ok=True)

    generate_dataset(tools_dir, seed=args.seed, include_decoy_exemplar=False)
    eval_tools = load_jsonl_dicts(tools_dir / "eval_tools.jsonl")

    if args.reuse_extracted is not None:
        src_extracted, sibling_summary = _resolve_reused_extracted_dir(args.reuse_extracted)
        prior_summary = (
            json.loads(sibling_summary.read_text(encoding="utf-8"))
            if sibling_summary is not None
            else {}
        )
        prior_extract_path = src_extracted / "extract_summary.json"
        prior_extract = (
            json.loads(prior_extract_path.read_text(encoding="utf-8"))
            if prior_extract_path.exists()
            else {}
        )
        train_raw_kept = load_jsonl_dicts(src_extracted / "train_raw.jsonl")
        eval_raw_kept = load_jsonl_dicts(src_extracted / "eval_raw.jsonl")
        if not train_raw_kept or not eval_raw_kept:
            raise RuntimeError(f"Reused extracted files in {src_extracted} are empty.")
        raw_pre_eval = (
            prior_summary.get("owner_pre_eval_metrics")
            or prior_extract.get("owner_pre_eval_metrics")
        )
        if raw_pre_eval:
            pre_eval_profile = _metrics_from_dict(raw_pre_eval)
            owner_pre_eval_dict = raw_pre_eval
        else:
            pre_eval_profile = compute_profile_metrics([str(r.get("reply") or "") for r in train_raw_kept])
            owner_pre_eval_dict = {
                "sample_count": pre_eval_profile.sample_count,
                "median_word_count": pre_eval_profile.median_word_count,
                "p75_word_count": pre_eval_profile.p75_word_count,
                "greeting_rate": pre_eval_profile.greeting_rate,
                "top_greetings": pre_eval_profile.top_greetings,
                "lowercase_start_rate": pre_eval_profile.lowercase_start_rate,
                "contraction_rate": pre_eval_profile.contraction_rate,
                "em_dash_rate": pre_eval_profile.em_dash_rate,
                "observed_cliche_rates": pre_eval_profile.observed_cliche_rates,
            }
        account_pk = prior_summary.get("account_pk", prior_extract.get("account_pk", args.account_pk))
        owner_first_name = (
            prior_summary.get("owner_first_name")
            or prior_extract.get("owner_first_name")
            or eval_raw_kept[0].get("owner_first_name")
            or "Me"
        )
        extract_summary = {
            "account_pk": account_pk,
            "owner_first_name": owner_first_name,
            "owner_pre_eval_metrics": owner_pre_eval_dict,
        }
        owner_domains = _lookup_owner_domains(args.cache_dir, account_pk)
        eval_raw_kept = [_refresh_eval_item_cards(item, pre_eval_profile, owner_domains) for item in eval_raw_kept]
        prior_fidelity = prior_summary.get("spark_fidelity") or {}
        eval_bucket_stats = prior_fidelity.get("eval_stats") or {
            "autonomous_candidates": sum(1 for r in eval_raw_kept if r.get("mode") == "autonomous"),
            "autonomous_demoted": 0,
            "autonomous_verified": sum(1 for r in eval_raw_kept if r.get("mode") == "autonomous"),
            "fail_reasons": {},
            "interactive_checked": sum(1 for r in eval_raw_kept if r.get("mode") != "autonomous"),
            "interactive_kept": sum(1 for r in eval_raw_kept if r.get("mode") != "autonomous"),
            "interactive_passed": sum(1 for r in eval_raw_kept if r.get("mode") != "autonomous"),
            "scanned": len(eval_raw_kept),
        }
        train_bucket_stats = prior_fidelity.get("train_stats") or {
            "autonomous_candidates": sum(1 for r in train_raw_kept if r.get("mode") == "autonomous"),
            "autonomous_demoted": 0,
            "autonomous_verified": sum(1 for r in train_raw_kept if r.get("mode") == "autonomous"),
            "fail_reasons": {},
            "interactive_checked": sum(1 for r in train_raw_kept if r.get("mode") != "autonomous"),
            "interactive_kept": sum(1 for r in train_raw_kept if r.get("mode") != "autonomous"),
            "interactive_passed": sum(1 for r in train_raw_kept if r.get("mode") != "autonomous"),
            "scanned": len(train_raw_kept),
        }
        spark_seconds = 0.0
        min_eval_ms = min(int(item["createdAtMillis"]) for item in eval_raw_kept)
        extracted_dir.mkdir(parents=True, exist_ok=True)
        (extracted_dir / "extract_summary.json").write_text(
            json.dumps(extract_summary, indent=2, sort_keys=True),
            encoding="utf-8",
        )
    else:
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

        train_raw_all = load_jsonl_dicts(extracted_dir / "train_raw.jsonl")
        eval_raw_all = load_jsonl_dicts(extracted_dir / "eval_raw.jsonl")
        pre_eval_profile = _metrics_from_dict(extract_summary["owner_pre_eval_metrics"])
        owner_domains = _lookup_owner_domains(args.cache_dir, extract_summary.get("account_pk"))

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
                "voice_card_rules_only": item.get("voice_card_rules_only", ""),
                "voice_card_metrics": item.get("voice_card_metrics"),
            }
        )

    causal_rules_by_key = (
        _build_causal_train_rules_map(train_raw_kept, owner_domains=owner_domains, fallback_profile=pre_eval_profile)
        if args.sft_include_rules
        else {}
    )
    default_rules_card = format_voice_card_guidance(
        pre_eval_profile,
        [],
        register_label="general owner style",
        max_chars=650,
        include_exemplars=False,
    )

    t_mine = time.perf_counter()
    sft_records: List[Dict] = []
    kto_records: List[Dict] = []
    for train_idx, item in enumerate(train_raw_kept):
        prompt = build_mail_user_prompt(item, item["spark"], mode=item["mode"])
        age_days = max(0.0, (min_eval_ms - int(item["createdAtMillis"])) / 86_400_000.0)
        weight = round(math.pow(0.5, age_days / 180.0), 6)
        item_key = str(item.get("train_id") or item.get("id") or train_idx)
        rules_card = causal_rules_by_key.get(item_key, default_rules_card)
        sft_system = (
            f"{REAL_MAIL_SYSTEM_PROMPT}\n\n{TRACK1_CARD_RULES}\n\n{rules_card}"
            if args.sft_include_rules and rules_card
            else REAL_MAIL_SYSTEM_PROMPT
        )
        sft_records.append(
            {
                "createdAtMillis": item["createdAtMillis"],
                "mode": item["mode"],
                "prompt": prompt,
                "completion": item["reply"],
                "register": item["register"],
                "system": sft_system,
                "weight": weight,
            }
        )

    if not args.skip_4b_kto:
        base_model, base_tokenizer = mlx_lm.load(args.model)
        try:
            for train_idx, item in enumerate(train_raw_kept):
                if args.kto_mine_limit > 0 and train_idx >= args.kto_mine_limit:
                    break
                prompt = build_mail_user_prompt(item, item["spark"], mode=item["mode"])
                age_days = max(0.0, (min_eval_ms - int(item["createdAtMillis"])) / 86_400_000.0)
                weight = round(math.pow(0.5, age_days / 180.0), 6)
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
    mining_seconds = round(time.perf_counter() - t_mine, 3) if not args.skip_4b_kto else 0.0

    rng = random.Random(args.seed)
    rng.shuffle(sft_records)
    rng.shuffle(kto_records)

    sft_path = args.work_dir / "sft_train.jsonl"
    kto_path = args.work_dir / "kto_train.jsonl"
    eval_path = args.work_dir / "eval_emails.jsonl"
    write_jsonl(sft_path, sft_records)
    write_jsonl(kto_path, kto_records)
    write_jsonl(eval_path, eval_items)

    train_metrics: Optional[Dict] = None
    if not args.skip_4b_sft:
        train_cmd = [
            sys.executable,
            str(Path(__file__).resolve().parent / "train_voice_lora.py"),
            "--model",
            args.model,
            "--sft-data",
            str(sft_path),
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
        if args.skip_4b_kto:
            train_cmd.append("--skip-kto")
        else:
            train_cmd.extend(["--kto-data", str(kto_path)])
        if args.grad_checkpoint:
            train_cmd.append("--grad-checkpoint")
        if not args.no_tool_replay:
            train_cmd.extend(["--tool-replay", str(tools_dir / "tool_replay.jsonl")])
        subprocess.run(train_cmd, check=True)
        train_metrics = json.loads((adapters_dir / "metrics.json").read_text(encoding="utf-8"))

    gemma_adapters_dir = args.work_dir / "adapters_gemma"
    gemma_train_metrics: Optional[Dict] = None
    if args.include_gemma_sft_lora:
        gemma_train_cmd = [
            sys.executable,
            str(Path(__file__).resolve().parent / "train_voice_lora.py"),
            "--model",
            spark_model_path,
            "--sft-data",
            str(sft_path),
            "--output-dir",
            str(gemma_adapters_dir),
            "--num-layers",
            str(args.num_layers),
            "--rank",
            str(args.gemma_rank),
            "--sft-epochs",
            str(args.gemma_sft_epochs),
            "--sft-lr",
            str(args.gemma_sft_lr),
            "--max-seq-len",
            str(args.max_seq_len),
            "--skip-kto",
            "--seed",
            str(args.seed),
        ]
        if args.grad_checkpoint:
            gemma_train_cmd.append("--grad-checkpoint")
        if not args.no_tool_replay:
            gemma_train_cmd.extend(["--tool-replay", str(tools_dir / "tool_replay.jsonl")])
        subprocess.run(gemma_train_cmd, check=True)
        gemma_train_metrics = json.loads((gemma_adapters_dir / "metrics.json").read_text(encoding="utf-8"))

    sft_cond_4b_name = "phase2_sft_lora_rules" if args.sft_include_rules else "phase2_sft_lora"
    sft_use_card = bool(args.sft_include_rules)
    sft_card_field = "voice_card_rules_only" if args.sft_include_rules else "voice_card_guidance"

    eval_specs_4b: List[Tuple[str, Optional[Path], bool, str]] = [
        ("base_zero_shot", None, False, "voice_card_guidance"),
        ("track1_voice_card", None, True, "voice_card_guidance"),
    ]
    if args.include_rules_only_4b:
        eval_specs_4b.append(("track1_rules_only_4b", None, True, "voice_card_rules_only"))
    if not args.skip_4b_sft:
        eval_specs_4b.append((sft_cond_4b_name, adapters_dir / "sft_adapter", sft_use_card, sft_card_field))
    if not args.skip_4b_kto:
        eval_specs_4b.append(("phase2_sft_kto_lora", adapters_dir / "kto_adapter", False, "voice_card_guidance"))

    cond_names: List[str] = [c for c, _, _, _ in eval_specs_4b]
    cond_results: List[Dict] = []
    rows_by_cond: Dict[str, List[Dict]] = {}
    for cname, adapter_dir, use_card, card_field in eval_specs_4b:
        agg, rows = _evaluate_real_condition(
            cname,
            model_path=args.model,
            adapter_path=adapter_dir,
            eval_items=eval_items,
            eval_tools=eval_tools,
            default_profile=pre_eval_profile,
            use_voice_card=use_card,
            card_field=card_field,
            gate_retry=args.gate_retry,
            autonomous_triage=args.autonomous_triage,
        )
        cond_results.append(agg)
        rows_by_cond[cname] = rows

    if args.include_gemma_sft_lora:
        gemma_sft_name = "gemma26b_sft_lora_rules" if args.sft_include_rules else "gemma26b_sft_lora"
        agg_gsft, rows_gsft = _evaluate_real_condition(
            gemma_sft_name,
            model_path=spark_model_path,
            adapter_path=gemma_adapters_dir / "sft_adapter",
            eval_items=eval_items,
            eval_tools=eval_tools,
            default_profile=pre_eval_profile,
            use_voice_card=sft_use_card,
            card_field=sft_card_field,
            gate_retry=args.gate_retry,
            autonomous_triage=args.autonomous_triage,
        )
        cond_names.append(gemma_sft_name)
        cond_results.append(agg_gsft)
        rows_by_cond[gemma_sft_name] = rows_gsft

    if args.include_gemma_track1 and spark_model_path != judge_model_path:
        agg_g, rows_g = _evaluate_real_condition(
            "gemma26b_track1",
            model_path=spark_model_path,
            adapter_path=None,
            eval_items=eval_items,
            eval_tools=eval_tools,
            default_profile=pre_eval_profile,
            use_voice_card=True,
            gate_retry=args.gate_retry,
            autonomous_triage=args.autonomous_triage,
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
                gate_retry=args.gate_retry,
                autonomous_triage=args.autonomous_triage,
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
        "training": (
            {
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
                "kto_wall_seconds": (train_metrics.get("kto") or {}).get("wall_seconds", 0.0),
                "kto_initial_loss": (train_metrics.get("kto") or {}).get("initial_loss", 0.0),
                "kto_final_loss": (train_metrics.get("kto") or {}).get("final_loss", 0.0),
                "z0_history": (train_metrics.get("kto") or {}).get("z0_history", []),
            }
            if train_metrics is not None
            else None
        ),
        "gemma_training": (
            {
                "model": gemma_train_metrics["model"],
                "model_type": gemma_train_metrics.get("model_type", ""),
                "lora_keys": gemma_train_metrics.get("lora_keys"),
                "peak_gpu_gb": gemma_train_metrics["peak_gpu_gb"],
                "grad_checkpoint": gemma_train_metrics.get("grad_checkpoint", False),
                "rank": gemma_train_metrics["rank"],
                "num_layers": gemma_train_metrics["num_layers"],
                "sft_examples": gemma_train_metrics["sft_examples"],
                "trainable_params": gemma_train_metrics["trainable_params"],
                "sft_wall_seconds": gemma_train_metrics["sft"]["wall_seconds"],
                "sft_initial_loss": gemma_train_metrics["sft"]["initial_loss"],
                "sft_final_loss": gemma_train_metrics["sft"]["final_loss"],
            }
            if gemma_train_metrics is not None
            else None
        ),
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
