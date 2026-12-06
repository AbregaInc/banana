import argparse
from collections import Counter
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from itertools import combinations
import json
import math
from pathlib import Path
import random
import re
import socket
import sqlite3
import threading
import time
from typing import Dict, List, Optional, Sequence, Tuple
from urllib.parse import parse_qs, urlparse

from extract_beta_dataset import decode_prepared_authored_text
from generate_synthetic_voice_dataset import VOICE_SYSTEM_PROMPT
from kto_math import load_jsonl_dicts, validate_kto_record, write_jsonl


DEFAULT_CONDITIONS: Tuple[str, ...] = (
    "base_zero_shot",
    "track1_voice_card",
    "phase2_sft_lora",
    "phase2_sft_kto_lora",
)

CANONICAL_CONDITION_ORDER: Tuple[str, ...] = DEFAULT_CONDITIONS + (
    "track1_rules_only_4b",
    "phase2_sft_lora_rules",
    "gemma26b_track1",
    "gemma26b_sft_lora",
    "gemma26b_sft_lora_rules",
)

MODEL_LABELS: Dict[str, str] = {
    "base_zero_shot": "Base (Qwen3.5-4B)",
    "track1_voice_card": "Track 1 (Voice Card)",
    "track1_rules_only_4b": "Track 1 Rules-Only (4B)",
    "phase2_sft_lora": "Phase 2 SFT LoRA",
    "phase2_sft_lora_rules": "Phase 2 SFT LoRA + Rules (4B)",
    "phase2_sft_kto_lora": "Phase 2 SFT+KTO LoRA",
    "gemma26b_track1": "Gemma-4-26B + Voice Card",
    "gemma26b_sft_lora": "Gemma-4-26B SFT LoRA",
    "gemma26b_sft_lora_rules": "Gemma-4-26B SFT LoRA + Rules",
}

TAG_OPTIONS: List[Dict[str, str]] = [
    {"id": "sounds_like_me", "label": "Sounds like me", "polarity": "pos"},
    {"id": "good_length", "label": "Right length", "polarity": "pos"},
    {"id": "good_facts", "label": "Gets facts right", "polarity": "pos"},
    {"id": "too_formal", "label": "Too formal", "polarity": "neg"},
    {"id": "too_robotic", "label": "Too robotic / AI clichés", "polarity": "neg"},
    {"id": "too_long", "label": "Too long", "polarity": "neg"},
    {"id": "too_short", "label": "Too short / terse", "polarity": "neg"},
    {"id": "wrong_tone", "label": "Wrong tone for recipient", "polarity": "neg"},
    {"id": "recaps_inbound", "label": "Recaps incoming email", "polarity": "neg"},
    {"id": "missing_fact", "label": "Missing key fact", "polarity": "neg"},
    {"id": "hallucinated_fact", "label": "Hallucinated fact", "polarity": "neg"},
    {"id": "awkward_phrasing", "label": "Awkward phrasing", "polarity": "neg"},
    {"id": "bad_intent", "label": "Intent spark is wrong", "polarity": "neg"},
]

VALID_CHOICES = frozenset({"a", "b", "equal", "both_bad", "bad_intent"})

_SECTION_RE = re.compile(r"^###\s+(real-eval-\d+)\b")
_COND_LINE_RE = re.compile(r"^-\s+\*\*`([a-z0-9_]+)`\s+\([^)]*\):\*\*\s+(.*)$")


def parse_report_drafts(report_path: Path) -> Dict[str, Dict[str, str]]:
    drafts_by_id: Dict[str, Dict[str, str]] = {}
    current_id: Optional[str] = None
    for line in report_path.read_text(encoding="utf-8").splitlines():
        sec = _SECTION_RE.match(line)
        if sec:
            current_id = sec.group(1)
            drafts_by_id.setdefault(current_id, {})
            continue
        if current_id is None:
            continue
        cond = _COND_LINE_RE.match(line)
        if cond:
            cname = cond.group(1)
            raw_text = cond.group(2).replace("\\|", "|").strip()
            drafts_by_id[current_id][cname] = raw_text
    return drafts_by_id


def _hydrate_threads_from_cache(
    cache_dir: Optional[Path],
    raw_by_eval_id: Dict[str, Dict],
    preferred_account_pk: Optional[int],
    max_thread_messages: int = 5,
) -> Dict[str, Dict]:
    hydrated: Dict[str, Dict] = {}
    if cache_dir is None:
        return hydrated
    index_path = cache_dir / "index.sqlite"
    blobs_path = cache_dir / "blobs.sqlite"
    if not index_path.exists() or not blobs_path.exists():
        return hydrated

    idx_conn = sqlite3.connect(f"file:{index_path}?mode=ro", uri=True, timeout=5.0)
    blobs_conn = sqlite3.connect(f"file:{blobs_path}?mode=ro", uri=True, timeout=5.0)
    try:
        thread_refs: List[Tuple[str, int, str, int, int]] = []
        all_gids: List[str] = []

        for eid, row in raw_by_eval_id.items():
            reply_gid = str(row.get("id") or "").strip()
            if not reply_gid:
                continue
            if preferred_account_pk is not None:
                anchor = idx_conn.execute(
                    """
                    SELECT m.account_pk, a.email, m.thread_pk, m.internal_date
                    FROM message m
                    JOIN account a ON a.account_pk = m.account_pk
                    WHERE m.account_pk = ? AND m.gmail_id = ?
                    LIMIT 1
                    """,
                    (int(preferred_account_pk), reply_gid),
                ).fetchone()
            else:
                anchor = idx_conn.execute(
                    """
                    SELECT m.account_pk, a.email, m.thread_pk, m.internal_date
                    FROM message m
                    JOIN account a ON a.account_pk = m.account_pk
                    WHERE m.gmail_id = ?
                    LIMIT 1
                    """,
                    (reply_gid,),
                ).fetchone()
            if not anchor:
                continue
            apk, account_email, tpk, reply_ts = (
                int(anchor[0]),
                str(anchor[1]).strip().lower(),
                int(anchor[2]),
                int(anchor[3]),
            )
            msgs = idx_conn.execute(
                """
                SELECT gmail_id, from_name, from_addr, internal_date, flags, subject, snippet
                FROM message
                WHERE account_pk = ?
                  AND thread_pk = ?
                  AND vis = 0
                  AND fetch_state = 2
                  AND internal_date < ?
                ORDER BY internal_date DESC, msg_pk DESC
                LIMIT ?
                """,
                (apk, tpk, reply_ts, max_thread_messages),
            ).fetchall()
            if not msgs:
                continue
            msgs.reverse()
            hydrated[eid] = {"account_email": account_email, "raw_messages": msgs}
            for m in msgs:
                all_gids.append(str(m[0]))
            thread_refs.append((eid, apk, account_email, tpk, reply_ts))

        blobs_by_key: Dict[Tuple[str, str], str] = {}
        account_groups: Dict[str, List[str]] = {}
        for eid, info in hydrated.items():
            acct = info["account_email"]
            for m in info["raw_messages"]:
                account_groups.setdefault(acct, []).append(str(m[0]))

        for acct, gids in account_groups.items():
            unique_gids = list(dict.fromkeys(gids))
            for start in range(0, len(unique_gids), 200):
                chunk = unique_gids[start : start + 200]
                placeholders = ",".join("?" * len(chunk))
                rows = blobs_conn.execute(
                    f"""
                    SELECT p.gmail_id, p.body FROM prepared p
                    JOIN content c USING(account, gmail_id)
                    WHERE p.account = ?
                      AND p.gmail_id IN ({placeholders})
                      AND p.source_rev = c.content_rev
                      AND length(p.body) <= 270000
                    """,
                    [acct, *chunk],
                ).fetchall()
                for gid, blob in rows:
                    text = decode_prepared_authored_text(blob)
                    if text:
                        blobs_by_key[(acct, str(gid))] = text

        result: Dict[str, Dict] = {}
        for eid, info in hydrated.items():
            acct = info["account_email"]
            formatted_msgs: List[Dict] = []
            subject = ""
            for gid, from_name, from_addr, ts, flags, subj, snippet in info["raw_messages"]:
                subj_str = str(subj or "").strip()
                if subj_str and not subject:
                    subject = subj_str
                is_from_me = bool(int(flags or 0) & 1)
                addr_str = str(from_addr or "").strip()
                name_str = str(from_name or "").strip()
                sender_label = name_str or addr_str or ("You" if is_from_me else "Correspondent")
                body = blobs_by_key.get((acct, str(gid))) or str(snippet or "").strip()
                formatted_msgs.append(
                    {
                        "gmail_id": str(gid),
                        "sender": sender_label,
                        "sender_email": addr_str,
                        "is_from_me": is_from_me,
                        "timestamp_millis": int(ts or 0),
                        "subject": subj_str,
                        "body": body,
                    }
                )
            result[eid] = {"subject": subject, "messages": formatted_msgs}
        return result
    finally:
        idx_conn.close()
        blobs_conn.close()


def load_trial_items(trial_dir: Path, cache_dir: Optional[Path] = None) -> List[Dict]:
    eval_emails_path = trial_dir / "eval_emails.jsonl"
    if not eval_emails_path.exists():
        raise FileNotFoundError(f"Missing {eval_emails_path}")
    eval_items = load_jsonl_dicts(eval_emails_path)

    eval_raw_path = trial_dir / "extracted" / "eval_raw.jsonl"
    raw_by_id: Dict[str, Dict] = {}
    if eval_raw_path.exists():
        for row in load_jsonl_dicts(eval_raw_path):
            raw_by_id[str(row.get("eval_id") or "")] = row

    extract_summary_path = trial_dir / "extracted" / "extract_summary.json"
    preferred_pk: Optional[int] = None
    if extract_summary_path.exists():
        summary_obj = json.loads(extract_summary_path.read_text(encoding="utf-8"))
        if summary_obj.get("account_pk") is not None:
            preferred_pk = int(summary_obj["account_pk"])

    outputs_path = trial_dir / "eval_outputs.json"
    report_path = trial_dir / "report.md"
    if outputs_path.exists():
        drafts_by_id = json.loads(outputs_path.read_text(encoding="utf-8"))
    elif report_path.exists():
        drafts_by_id = parse_report_drafts(report_path)
    else:
        raise FileNotFoundError(f"Missing eval_outputs.json or report.md in {trial_dir}")

    hydrated = _hydrate_threads_from_cache(cache_dir, raw_by_id, preferred_pk)

    loaded: List[Dict] = []
    for item in eval_items:
        eid = str(item["eval_id"])
        raw = raw_by_id.get(eid, {})
        thread_info = hydrated.get(eid)
        subject = str(raw.get("subject") or "").strip()
        if thread_info and thread_info.get("subject"):
            subject = thread_info["subject"]
        messages = (
            thread_info["messages"]
            if thread_info and thread_info.get("messages")
            else [
                {
                    "gmail_id": str(raw.get("inbound_gmail_id") or eid),
                    "sender": str(item.get("recipient") or "Correspondent"),
                    "sender_email": str(item.get("recipient") or ""),
                    "is_from_me": False,
                    "timestamp_millis": int(raw.get("createdAtMillis") or 0),
                    "subject": subject,
                    "body": str(item.get("inbound") or ""),
                }
            ]
        )
        drafts = dict(drafts_by_id.get(eid, {}))
        loaded.append(
            {
                "eval_id": eid,
                "mode": str(item.get("mode") or "interactive"),
                "register": str(item.get("register") or "external"),
                "recipient": str(item.get("recipient") or ""),
                "subject": subject or "Email thread",
                "messages": messages,
                "inbound": str(item.get("inbound") or ""),
                "spark": str(item.get("spark") or ""),
                "prompt": str(item.get("prompt") or ""),
                "system": str(item.get("system") or VOICE_SYSTEM_PROMPT),
                "owner_reply": str(item.get("owner_reply") or ""),
                "createdAtMillis": int(raw.get("createdAtMillis") or 0),
                "drafts": drafts,
            }
        )
    return loaded


def _detect_active_conditions(items: Sequence[Dict]) -> Tuple[str, ...]:
    present = set()
    for item in items:
        drafts = item.get("drafts", {})
        if not isinstance(drafts, dict):
            continue
        for key, value in drafts.items():
            if not str(key).startswith("_") and isinstance(value, str) and value.strip():
                present.add(str(key))
    ordered = [cond for cond in CANONICAL_CONDITION_ORDER if cond in present]
    extras = sorted(cond for cond in present if cond not in CANONICAL_CONDITION_ORDER)
    result = tuple(ordered + extras)
    return result or DEFAULT_CONDITIONS


def build_arena_pairs(
    items: Sequence[Dict],
    conditions: Optional[Sequence[str]] = None,
    seed: int = 42,
) -> List[Dict]:
    active_conditions = tuple(conditions) if conditions is not None else _detect_active_conditions(items)
    matchups = list(combinations(active_conditions, 2))
    rng = random.Random(seed)
    pairs: List[Dict] = []
    n_matchups = len(matchups)
    if n_matchups == 0:
        return pairs

    for round_idx in range(n_matchups):
        for item_idx, item in enumerate(items):
            c1, c2 = matchups[(item_idx + round_idx) % n_matchups]
            drafts = item.get("drafts", {})
            if c1 not in drafts or c2 not in drafts:
                continue
            t1 = str(drafts[c1]).strip()
            t2 = str(drafts[c2]).strip()
            if " ".join(t1.lower().split()) == " ".join(t2.lower().split()):
                continue
            low, high = sorted((c1, c2))
            if rng.random() < 0.5:
                left_model, right_model = low, high
            else:
                left_model, right_model = high, low
            pair_id = f"{item['eval_id']}__{low}_vs_{high}"
            pairs.append(
                {
                    "pair_id": pair_id,
                    "eval_id": item["eval_id"],
                    "round": round_idx + 1,
                    "left_model": left_model,
                    "right_model": right_model,
                    "left_text": str(drafts[left_model]),
                    "right_text": str(drafts[right_model]),
                }
            )
    return pairs


class ArenaStore:
    def __init__(
        self,
        trial_dir: Path,
        items: Sequence[Dict],
        pairs: Sequence[Dict],
    ) -> None:
        self.trial_dir = trial_dir
        self.votes_path = trial_dir / "arena_votes.jsonl"
        self.kto_export_path = trial_dir / "arena_kto_export.jsonl"
        self.items_by_id: Dict[str, Dict] = {item["eval_id"]: item for item in items}
        self.pairs: List[Dict] = list(pairs)
        self.pairs_by_id: Dict[str, Dict] = {pair["pair_id"]: pair for pair in pairs}
        self._lock = threading.Lock()
        self.votes_by_pair: Dict[str, Dict] = {}
        self._load_votes()

    def _load_votes(self) -> None:
        if not self.votes_path.exists():
            return
        for obj in load_jsonl_dicts(self.votes_path):
            pid = str(obj.get("pair_id") or "")
            if pid in self.pairs_by_id and obj.get("choice") in VALID_CHOICES:
                self.votes_by_pair[pid] = obj

    def _persist_votes_locked(self) -> None:
        ordered = [
            self.votes_by_pair[p["pair_id"]]
            for p in self.pairs
            if p["pair_id"] in self.votes_by_pair
        ]
        write_jsonl(self.votes_path, ordered)
        self._export_kto_locked(ordered)

    def _build_kto_records_locked(self, ordered_votes: Sequence[Dict]) -> List[Dict]:
        records: List[Dict] = []
        for vote in ordered_votes:
            pair = self.pairs_by_id.get(vote["pair_id"])
            if pair is None:
                continue
            item = self.items_by_id.get(pair["eval_id"])
            if item is None:
                continue
            choice = vote["choice"]
            if choice == "bad_intent":
                continue
            prompt = item["prompt"]
            system = item["system"]
            reg = item["register"]
            ts = int(vote.get("voted_at_millis") or int(time.time() * 1000))
            left_text = pair["left_text"].strip()
            right_text = pair["right_text"].strip()
            rewrite = str(vote.get("rewrite") or "").strip()
            owner_reply = item["owner_reply"].strip()

            def append_rec(completion: str, desirable: bool, weight: float, source: str) -> None:
                comp = completion.strip()
                if not comp or not prompt.strip():
                    return
                rec = {
                    "prompt": prompt,
                    "system": system,
                    "completion": comp,
                    "desirable": bool(desirable),
                    "weight": float(weight),
                    "source": source,
                    "register": reg,
                    "createdAtMillis": ts,
                    "pair_id": pair["pair_id"],
                }
                if validate_kto_record(rec) is None:
                    records.append(rec)

            if choice == "a":
                append_rec(left_text, True, 1.0, "human_arena_win")
                append_rec(right_text, False, 1.0, "human_arena_loss")
                if rewrite:
                    append_rec(rewrite, True, 1.25, "human_arena_rewrite")
            elif choice == "b":
                append_rec(right_text, True, 1.0, "human_arena_win")
                append_rec(left_text, False, 1.0, "human_arena_loss")
                if rewrite:
                    append_rec(rewrite, True, 1.25, "human_arena_rewrite")
            elif choice == "equal":
                append_rec(left_text, True, 0.75, "human_arena_tie_good")
                append_rec(right_text, True, 0.75, "human_arena_tie_good")
                if rewrite:
                    append_rec(rewrite, True, 1.25, "human_arena_rewrite")
            elif choice == "both_bad":
                append_rec(left_text, False, 1.0, "human_arena_both_bad")
                append_rec(right_text, False, 1.0, "human_arena_both_bad")
                if rewrite:
                    append_rec(rewrite, True, 1.25, "human_arena_rewrite")
                elif owner_reply:
                    append_rec(owner_reply, True, 1.0, "human_arena_owner_fallback")
        return records

    def _export_kto_locked(self, ordered_votes: Sequence[Dict]) -> List[Dict]:
        records = self._build_kto_records_locked(ordered_votes)
        write_jsonl(self.kto_export_path, records)
        return records

    def export_kto(self) -> int:
        with self._lock:
            ordered = [
                self.votes_by_pair[p["pair_id"]]
                for p in self.pairs
                if p["pair_id"] in self.votes_by_pair
            ]
            records = self._export_kto_locked(ordered)
            return len(records)

    def submit_vote(
        self,
        pair_id: str,
        choice: str,
        tags: Sequence[str] = (),
        note: str = "",
        rewrite: str = "",
        tags_a: Sequence[str] = (),
        tags_b: Sequence[str] = (),
    ) -> Dict:
        if pair_id not in self.pairs_by_id:
            raise KeyError(f"Unknown pair_id: {pair_id}")
        if choice not in VALID_CHOICES:
            raise ValueError(f"Invalid choice: {choice}")
        pair = self.pairs_by_id[pair_id]
        clean_tags_a = list(dict.fromkeys(str(t).strip() for t in tags_a if str(t).strip()))
        clean_tags_b = list(dict.fromkeys(str(t).strip() for t in tags_b if str(t).strip()))
        clean_tags = list(dict.fromkeys(str(t).strip() for t in tags if str(t).strip()))
        if not clean_tags and (clean_tags_a or clean_tags_b):
            clean_tags = list(dict.fromkeys(clean_tags_a + clean_tags_b))
        voted_at = int(time.time() * 1000)
        vote = {
            "pair_id": pair_id,
            "eval_id": pair["eval_id"],
            "left_model": pair["left_model"],
            "right_model": pair["right_model"],
            "choice": choice,
            "tags": clean_tags,
            "tags_a": clean_tags_a,
            "tags_b": clean_tags_b,
            "note": str(note or "").strip(),
            "rewrite": str(rewrite or "").strip(),
            "propagated": False,
            "voted_at_millis": voted_at,
        }
        propagated_votes: List[Dict] = []
        with self._lock:
            self.votes_by_pair[pair_id] = vote
            if choice == "bad_intent":
                target_eval_id = pair["eval_id"]
                for sibling in self.pairs:
                    spid = sibling["pair_id"]
                    if sibling["eval_id"] == target_eval_id and spid != pair_id and spid not in self.votes_by_pair:
                        sib_vote = {
                            "pair_id": spid,
                            "eval_id": target_eval_id,
                            "left_model": sibling["left_model"],
                            "right_model": sibling["right_model"],
                            "choice": "bad_intent",
                            "tags": clean_tags,
                            "tags_a": clean_tags_a,
                            "tags_b": clean_tags_b,
                            "note": vote["note"],
                            "rewrite": "",
                            "propagated": True,
                            "voted_at_millis": voted_at,
                        }
                        self.votes_by_pair[spid] = sib_vote
                        propagated_votes.append(sib_vote)
            self._persist_votes_locked()
            item = self.items_by_id[pair["eval_id"]]
            revealed = self._revealed_payload(pair, item)
            leaderboard = self._compute_leaderboard_locked()
            progress = self._progress_locked()
        return {
            "ok": True,
            "vote": vote,
            "propagated_votes": propagated_votes,
            "revealed": revealed,
            "progress": progress,
            "leaderboard": leaderboard,
        }

    def unvote(self, pair_id: str) -> Dict:
        with self._lock:
            removed_vote = self.votes_by_pair.pop(pair_id, None)
            removed = removed_vote is not None
            cleared_pair_ids: List[str] = [pair_id] if removed else []
            if removed_vote and removed_vote.get("choice") == "bad_intent":
                target_eval_id = removed_vote["eval_id"]
                for sibling in self.pairs:
                    spid = sibling["pair_id"]
                    if sibling["eval_id"] == target_eval_id and spid in self.votes_by_pair:
                        if self.votes_by_pair[spid].get("choice") == "bad_intent":
                            self.votes_by_pair.pop(spid, None)
                            cleared_pair_ids.append(spid)
            self._persist_votes_locked()
            leaderboard = self._compute_leaderboard_locked()
            progress = self._progress_locked()
        return {
            "ok": True,
            "removed": removed,
            "cleared_pair_ids": cleared_pair_ids,
            "progress": progress,
            "leaderboard": leaderboard,
        }

    @staticmethod
    def _revealed_payload(pair: Dict, item: Dict) -> Dict:
        left_m = pair["left_model"]
        right_m = pair["right_model"]
        return {
            "left_model": left_m,
            "right_model": right_m,
            "left_label": MODEL_LABELS.get(left_m, left_m),
            "right_label": MODEL_LABELS.get(right_m, right_m),
            "owner_reply": item["owner_reply"],
        }

    def _progress_locked(self) -> Dict:
        ordered = [
            self.votes_by_pair[p["pair_id"]]
            for p in self.pairs
            if p["pair_id"] in self.votes_by_pair
        ]
        kto = self._build_kto_records_locked(ordered)
        pos = sum(1 for r in kto if r["desirable"])
        neg = len(kto) - pos
        bad_intent_emails = len({v["eval_id"] for v in ordered if v.get("choice") == "bad_intent"})
        return {
            "voted_count": len(ordered),
            "total_pairs": len(self.pairs),
            "bad_intent_emails": bad_intent_emails,
            "kto_total_records": len(kto),
            "kto_positive_count": pos,
            "kto_negative_count": neg,
            "votes_path": str(self.votes_path),
            "kto_export_path": str(self.kto_export_path),
        }

    def _compute_leaderboard_locked(self) -> Dict:
        models = sorted(
            {pair["left_model"] for pair in self.pairs}
            | {pair["right_model"] for pair in self.pairs},
            key=lambda m: list(DEFAULT_CONDITIONS).index(m) if m in DEFAULT_CONDITIONS else 99,
        )
        stats: Dict[str, Dict] = {
            m: {
                "model": m,
                "label": MODEL_LABELS.get(m, m),
                "wins": 0,
                "losses": 0,
                "equal": 0,
                "both_bad": 0,
                "comparisons": 0,
                "tags": Counter(),
            }
            for m in models
        }
        ordered_modes = [
            mode
            for mode in ("autonomous", "interactive")
            if any(item.get("mode", "interactive") == mode for item in self.items_by_id.values())
        ]
        extra_modes = sorted(
            {str(item.get("mode") or "interactive") for item in self.items_by_id.values()}
            - set(ordered_modes)
        )
        active_modes = ordered_modes + extra_modes
        mode_stats: Dict[str, Dict[str, Dict[str, int]]] = {
            mode: {
                m: {
                    "wins": 0,
                    "losses": 0,
                    "equal": 0,
                    "both_bad": 0,
                    "comparisons": 0,
                }
                for m in models
            }
            for mode in active_modes
        }
        matchup_records: Dict[Tuple[str, str], Dict[str, int]] = {}
        elo_events: List[Tuple[str, str, float]] = []
        recent_notes: List[Dict] = []
        bad_intent_eval_ids = set()

        ordered_votes = sorted(
            self.votes_by_pair.values(),
            key=lambda v: -int(v.get("voted_at_millis") or 0),
        )
        for vote in ordered_votes:
            pair = self.pairs_by_id.get(vote["pair_id"])
            if pair is None:
                continue
            lm = pair["left_model"]
            rm = pair["right_model"]
            ch = vote["choice"]
            if ch == "bad_intent":
                bad_intent_eval_ids.add(vote["eval_id"])
                if not vote.get("propagated"):
                    recent_notes.append(
                        {
                            "pair_id": vote["pair_id"],
                            "eval_id": vote["eval_id"],
                            "left_label": MODEL_LABELS.get(lm, lm),
                            "right_label": MODEL_LABELS.get(rm, rm),
                            "choice": ch,
                            "tags": list(vote.get("tags") or []),
                            "tags_a": list(vote.get("tags_a") or []),
                            "tags_b": list(vote.get("tags_b") or []),
                            "note": vote.get("note", ""),
                            "rewrite": vote.get("rewrite", ""),
                            "voted_at_millis": vote.get("voted_at_millis", 0),
                        }
                    )
                continue
            item_mode = str(self.items_by_id.get(vote["eval_id"], {}).get("mode") or "interactive")
            mstats = mode_stats.get(item_mode)
            stats[lm]["comparisons"] += 1
            stats[rm]["comparisons"] += 1
            if mstats is not None:
                mstats[lm]["comparisons"] += 1
                mstats[rm]["comparisons"] += 1

            low, high = sorted((lm, rm))
            mk = (low, high)
            mrec = matchup_records.setdefault(
                mk,
                {
                    "model_a": low,
                    "model_b": high,
                    "label_a": MODEL_LABELS.get(low, low),
                    "label_b": MODEL_LABELS.get(high, high),
                    "a_wins": 0,
                    "b_wins": 0,
                    "equal": 0,
                    "both_bad": 0,
                },
            )

            tags_a = list(vote.get("tags_a") or ())
            tags_b = list(vote.get("tags_b") or ())
            if tags_a or tags_b:
                for tag in tags_a:
                    stats[lm]["tags"][tag] += 1
                for tag in tags_b:
                    stats[rm]["tags"][tag] += 1
            else:
                for tag in vote.get("tags") or ():
                    if ch == "a":
                        stats[lm]["tags"][tag] += 1
                        stats[rm]["tags"][tag] += 1
                    elif ch == "b":
                        stats[rm]["tags"][tag] += 1
                        stats[lm]["tags"][tag] += 1
                    else:
                        stats[lm]["tags"][tag] += 1
                        stats[rm]["tags"][tag] += 1

            if ch == "a":
                stats[lm]["wins"] += 1
                stats[rm]["losses"] += 1
                if mstats is not None:
                    mstats[lm]["wins"] += 1
                    mstats[rm]["losses"] += 1
                elo_events.append((lm, rm, 1.0))
                if lm == low:
                    mrec["a_wins"] += 1
                else:
                    mrec["b_wins"] += 1
            elif ch == "b":
                stats[rm]["wins"] += 1
                stats[lm]["losses"] += 1
                if mstats is not None:
                    mstats[rm]["wins"] += 1
                    mstats[lm]["losses"] += 1
                elo_events.append((lm, rm, 0.0))
                if rm == low:
                    mrec["a_wins"] += 1
                else:
                    mrec["b_wins"] += 1
            elif ch == "equal":
                stats[lm]["equal"] += 1
                stats[rm]["equal"] += 1
                if mstats is not None:
                    mstats[lm]["equal"] += 1
                    mstats[rm]["equal"] += 1
                elo_events.append((lm, rm, 0.5))
                mrec["equal"] += 1
            elif ch == "both_bad":
                stats[lm]["both_bad"] += 1
                stats[rm]["both_bad"] += 1
                if mstats is not None:
                    mstats[lm]["both_bad"] += 1
                    mstats[rm]["both_bad"] += 1
                mrec["both_bad"] += 1

            if vote.get("note") or vote.get("rewrite") or vote.get("tags") or vote.get("tags_a") or vote.get("tags_b"):
                recent_notes.append(
                    {
                        "pair_id": vote["pair_id"],
                        "eval_id": vote["eval_id"],
                        "left_label": MODEL_LABELS.get(lm, lm),
                        "right_label": MODEL_LABELS.get(rm, rm),
                        "choice": ch,
                        "tags": list(vote.get("tags") or []),
                        "tags_a": list(vote.get("tags_a") or []),
                        "tags_b": list(vote.get("tags_b") or []),
                        "note": vote.get("note", ""),
                        "rewrite": vote.get("rewrite", ""),
                        "voted_at_millis": vote.get("voted_at_millis", 0),
                    }
                )

        ratings: Dict[str, float] = {m: 1000.0 for m in models}
        if elo_events:
            for _ in range(32):
                deltas: Dict[str, float] = {m: 0.0 for m in models}
                for a, b, score_a in elo_events:
                    exp_a = 1.0 / (1.0 + math.pow(10.0, (ratings[b] - ratings[a]) / 400.0))
                    step = 24.0 * (score_a - exp_a)
                    deltas[a] += step
                    deltas[b] -= step
                for m in models:
                    ratings[m] += deltas[m] / max(1.0, len(elo_events) / max(1, len(models)))
                mean_r = sum(ratings.values()) / max(1, len(models))
                for m in models:
                    ratings[m] += 1000.0 - mean_r

        ranked: List[Dict] = []
        for m in models:
            st = stats[m]
            cmp_n = st["comparisons"]
            win_rate = st["wins"] / cmp_n if cmp_n else 0.0
            good_rate = (st["wins"] + st["equal"]) / cmp_n if cmp_n else 0.0
            bad_rate = st["both_bad"] / cmp_n if cmp_n else 0.0
            ranked.append(
                {
                    "model": m,
                    "label": st["label"],
                    "elo": round(ratings[m]),
                    "wins": st["wins"],
                    "losses": st["losses"],
                    "equal": st["equal"],
                    "both_bad": st["both_bad"],
                    "comparisons": cmp_n,
                    "win_rate": round(win_rate, 4),
                    "good_rate": round(good_rate, 4),
                    "both_bad_rate": round(bad_rate, 4),
                    "top_tags": [
                        {"tag": tag, "count": cnt}
                        for tag, cnt in st["tags"].most_common(4)
                    ],
                }
            )
        ranked.sort(
            key=lambda r: (-r["elo"], -r["win_rate"], r["both_bad_rate"], r["model"])
        )
        by_mode: Dict[str, List[Dict]] = {}
        for mode in active_modes:
            rows_for_mode: List[Dict] = []
            for m in models:
                st_m = mode_stats[mode][m]
                cmp_m = st_m["comparisons"]
                rows_for_mode.append(
                    {
                        "model": m,
                        "label": MODEL_LABELS.get(m, m),
                        "wins": st_m["wins"],
                        "losses": st_m["losses"],
                        "equal": st_m["equal"],
                        "both_bad": st_m["both_bad"],
                        "comparisons": cmp_m,
                        "win_rate": round(st_m["wins"] / cmp_m, 4) if cmp_m else 0.0,
                        "good_rate": round((st_m["wins"] + st_m["equal"]) / cmp_m, 4) if cmp_m else 0.0,
                        "both_bad_rate": round(st_m["both_bad"] / cmp_m, 4) if cmp_m else 0.0,
                    }
                )
            by_mode[mode] = rows_for_mode
        return {
            "models": ranked,
            "by_mode": by_mode,
            "matchups": list(matchup_records.values()),
            "bad_intent_emails": len(bad_intent_eval_ids),
            "progress": self._progress_locked(),
            "recent_notes": recent_notes[:25],
        }

    def state_payload(self) -> Dict:
        with self._lock:
            serial_pairs: List[Dict] = []
            for pair in self.pairs:
                pid = pair["pair_id"]
                item = self.items_by_id[pair["eval_id"]]
                vote = self.votes_by_pair.get(pid)
                entry: Dict = {
                    "pair_id": pid,
                    "eval_id": pair["eval_id"],
                    "mode": item.get("mode", "interactive"),
                    "round": pair["round"],
                    "register": item["register"],
                    "recipient": item["recipient"],
                    "subject": item["subject"],
                    "messages": item["messages"],
                    "spark": item["spark"],
                    "left_text": pair["left_text"],
                    "right_text": pair["right_text"],
                    "vote": vote,
                }
                if vote is not None:
                    entry["revealed"] = self._revealed_payload(pair, item)
                serial_pairs.append(entry)
            return {
                "pairs": serial_pairs,
                "votes": dict(self.votes_by_pair),
                "progress": self._progress_locked(),
                "tag_options": TAG_OPTIONS,
            }

    def owner_payload(self, eval_id: str) -> Optional[Dict]:
        item = self.items_by_id.get(eval_id)
        if item is None:
            return None
        return {"eval_id": eval_id, "owner_reply": item["owner_reply"]}

    def leaderboard_payload(self) -> Dict:
        with self._lock:
            return self._compute_leaderboard_locked()


class ArenaHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True

    def __init__(self, server_address: Tuple[str, int], store: ArenaStore, ui_html: str) -> None:
        self.store = store
        self.ui_html_bytes = ui_html.encode("utf-8")
        super().__init__(server_address, ArenaRequestHandler)


class ArenaRequestHandler(BaseHTTPRequestHandler):
    def log_message(self, format: str, *args) -> None:
        return

    def _send_json(self, payload: Dict, status: int = HTTPStatus.OK) -> None:
        body = json.dumps(payload, sort_keys=True).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _send_html(self, body: bytes) -> None:
        self.send_response(HTTPStatus.OK)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _read_json_body(self) -> Dict:
        length = int(self.headers.get("Content-Length") or 0)
        if length <= 0 or length > 2_000_000:
            raise ValueError("Invalid request body length")
        raw = self.rfile.read(length)
        obj = json.loads(raw.decode("utf-8"))
        if not isinstance(obj, dict):
            raise ValueError("Expected JSON object")
        return obj

    def do_GET(self) -> None:
        parsed = urlparse(self.path)
        server: ArenaHTTPServer = self.server
        if parsed.path in ("/", "/index.html"):
            self._send_html(server.ui_html_bytes)
            return
        if parsed.path == "/api/state":
            self._send_json(server.store.state_payload())
            return
        if parsed.path == "/api/leaderboard":
            self._send_json(server.store.leaderboard_payload())
            return
        if parsed.path == "/api/owner":
            qs = parse_qs(parsed.query)
            eval_id = (qs.get("eval_id") or [""])[0]
            payload = server.store.owner_payload(eval_id)
            if payload is None:
                self._send_json({"error": "unknown_eval_id"}, status=HTTPStatus.NOT_FOUND)
                return
            self._send_json(payload)
            return
        self._send_json({"error": "not_found"}, status=HTTPStatus.NOT_FOUND)

    def do_POST(self) -> None:
        parsed = urlparse(self.path)
        server: ArenaHTTPServer = self.server
        try:
            body = self._read_json_body()
        except Exception as exc:
            self._send_json({"error": str(exc)}, status=HTTPStatus.BAD_REQUEST)
            return

        if parsed.path == "/api/vote":
            try:
                res = server.store.submit_vote(
                    pair_id=str(body.get("pair_id") or ""),
                    choice=str(body.get("choice") or ""),
                    tags=body.get("tags") or [],
                    note=str(body.get("note") or ""),
                    rewrite=str(body.get("rewrite") or ""),
                    tags_a=body.get("tags_a") or [],
                    tags_b=body.get("tags_b") or [],
                )
            except KeyError as exc:
                self._send_json({"error": str(exc)}, status=HTTPStatus.NOT_FOUND)
                return
            except ValueError as exc:
                self._send_json({"error": str(exc)}, status=HTTPStatus.BAD_REQUEST)
                return
            self._send_json(res)
            return

        if parsed.path == "/api/unvote":
            pair_id = str(body.get("pair_id") or "")
            if not pair_id:
                self._send_json({"error": "missing pair_id"}, status=HTTPStatus.BAD_REQUEST)
                return
            self._send_json(server.store.unvote(pair_id))
            return

        self._send_json({"error": "not_found"}, status=HTTPStatus.NOT_FOUND)


def _find_open_port(hosts: Sequence[str], start_port: int) -> int:
    if start_port == 0:
        return 0
    for port in range(start_port, start_port + 25):
        all_free = True
        for host in hosts:
            with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
                try:
                    sock.bind((host, port))
                except OSError:
                    all_free = False
                    break
        if all_free:
            return port
    raise OSError(f"No open port in {start_port}..{start_port + 24}")


def create_arena_server(
    trial_dir: Path,
    cache_dir: Optional[Path] = None,
    port: int = 8787,
    seed: int = 42,
    ui_path: Optional[Path] = None,
    host: str = "127.0.0.1",
    conditions: Optional[Sequence[str]] = None,
) -> ArenaHTTPServer:
    items = load_trial_items(trial_dir, cache_dir=cache_dir)
    pairs = build_arena_pairs(items, conditions=conditions, seed=seed)
    store = ArenaStore(trial_dir=trial_dir, items=items, pairs=pairs)
    html_file = ui_path or (Path(__file__).resolve().parent / "arena_ui.html")
    ui_html = html_file.read_text(encoding="utf-8")
    chosen_port = _find_open_port([host], port)
    return ArenaHTTPServer((host, chosen_port), store=store, ui_html=ui_html)


def main() -> None:
    parser = argparse.ArgumentParser(description="Local blind A/B Email Voice Arena server.")
    parser.add_argument("--trial-dir", type=Path, required=True)
    parser.add_argument("--cache-dir", type=Path, default=None)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8787)
    parser.add_argument("--conditions", default="")
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args()

    hosts = list(dict.fromkeys(h.strip() for h in str(args.host).split(",") if h.strip()))
    if not hosts:
        hosts = ["127.0.0.1"]
    selected_conditions = [
        c.strip() for c in str(args.conditions or "").split(",") if c.strip()
    ] or None

    items = load_trial_items(args.trial_dir, cache_dir=args.cache_dir)
    pairs = build_arena_pairs(items, conditions=selected_conditions, seed=args.seed)
    store = ArenaStore(trial_dir=args.trial_dir, items=items, pairs=pairs)
    html_file = Path(__file__).resolve().parent / "arena_ui.html"
    ui_html = html_file.read_text(encoding="utf-8")
    chosen_port = _find_open_port(hosts, args.port)
    servers = [ArenaHTTPServer((host, chosen_port), store=store, ui_html=ui_html) for host in hosts]
    bound_port = servers[0].server_address[1]
    for host in hosts:
        print(f"ARENA_URL=http://{host}:{bound_port}", flush=True)
    for srv in servers[1:]:
        threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        servers[0].serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        for srv in servers:
            srv.server_close()


if __name__ == "__main__":
    main()
