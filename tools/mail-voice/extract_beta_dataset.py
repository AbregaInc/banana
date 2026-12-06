from collections import Counter
from dataclasses import asdict
import json
import math
from pathlib import Path
import re
import sqlite3
from typing import Dict, List, Optional, Sequence, Tuple
import zlib

from voice_gate import (
    VoiceProfileMetrics,
    compute_weighted_profile_metrics,
    format_voice_card_guidance,
    word_count,
)

GENERAL_LOOKBACK_DAYS = 548
DIRECT_LOOKBACK_DAYS = 730
RECENCY_HALF_LIFE_DAYS = 180.0
MILLIS_PER_DAY = 86_400_000

PUBLIC_MAIL_DOMAINS = frozenset({
    "gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com",
    "outlook.com", "hotmail.com", "live.com", "yahoo.com", "proton.me",
    "protonmail.com", "fastmail.com", "aol.com",
})

_URL_STRIP_RE = re.compile(r"<?https?://\S+>?", re.IGNORECASE)
_BOILERPLATE_RE = re.compile(
    r"(?:----------\s*forwarded message|begin forwarded message:|-----\s*original message\s*-----|out of office|automatic reply|auto-reply|currently away from|limited access to email|i am away from the office|reacted via gmail|reacted to your message)",
    re.IGNORECASE,
)
_RESIDUAL_WROTE_RE = re.compile(r"(?:^|\n)\s*On [^\n]{5,160}\bwrote:\s*(?:$|\n[\s\S]*)", re.IGNORECASE)
_RESIDUAL_ORIGINAL_RE = re.compile(r"(?:^|\n)\s*-{3,}\s*Original Message\s*-{3,}[\s\S]*$", re.IGNORECASE)
_RESIDUAL_MOBILE_FOOTER_RE = re.compile(
    r"(?:^|\n)\s*Sent from (?:Banana|my iPhone|my iPad|Mail for iOS)[^\n]*\s*$",
    re.IGNORECASE,
)
_INLINE_HEADER_LINE_RE = re.compile(
    r"^(?:from|sent|date|to|cc|subject|reply-to)\s*:",
    re.IGNORECASE,
)


def clip_at_word_boundary(text: str, max_chars: int) -> str:
    trimmed = text.strip()
    if len(trimmed) <= max_chars:
        return trimmed
    prefix = trimmed[: max(0, max_chars)]
    space = prefix.rfind(" ")
    if space > max_chars // 2:
        return prefix[:space].strip()
    return prefix.strip()


def strip_residual_quoted_tail(text: str) -> str:
    cleaned = _RESIDUAL_WROTE_RE.sub("", text)
    cleaned = _RESIDUAL_ORIGINAL_RE.sub("", cleaned)
    cleaned = _RESIDUAL_MOBILE_FOOTER_RE.sub("", cleaned)
    return cleaned.strip()


def _collapse_ws_with_spans(text: str) -> Tuple[str, List[int]]:
    chars: List[str] = []
    spans: List[int] = []
    in_space = True
    for idx, ch in enumerate(text):
        if ch.isspace():
            if not in_space:
                chars.append(" ")
                spans.append(idx)
                in_space = True
        else:
            chars.append(ch)
            spans.append(idx)
            in_space = False
    if chars and chars[-1] == " ":
        chars.pop()
        spans.pop()
    return "".join(chars), spans


def _strip_trailing_inline_headers(prefix: str) -> str:
    lines = prefix.splitlines()
    end = len(lines)
    while end > 0 and not lines[end - 1].strip():
        end -= 1
    header_end = end
    header_count = 0
    saw_from = False
    while end > 0 and _INLINE_HEADER_LINE_RE.match(lines[end - 1].strip()):
        if lines[end - 1].strip().lower().startswith("from:"):
            saw_from = True
        header_count += 1
        end -= 1
    if header_count >= 2 or (saw_from and header_count >= 1):
        return "\n".join(lines[:end]).strip()
    return "\n".join(lines[:header_end]).strip()


def strip_inline_inbound_paste(reply: str, inbound: str) -> str:
    trimmed = reply.strip()
    norm_reply, reply_spans = _collapse_ws_with_spans(trimmed)
    norm_inbound = " ".join(inbound.split())
    if len(norm_reply) < 40 or len(norm_inbound) < 40:
        return trimmed

    anchor_len = 40
    best_hit: Optional[int] = None
    pos = 0
    max_start = len(norm_inbound) - anchor_len
    while pos <= max_start:
        anchor = norm_inbound[pos : pos + anchor_len]
        search_from = 0
        while True:
            hit = norm_reply.find(anchor, search_from)
            if hit == -1:
                break
            r_start, i_start = hit, pos
            while r_start > 0 and i_start > 0 and norm_reply[r_start - 1] == norm_inbound[i_start - 1]:
                r_start -= 1
                i_start -= 1
            while r_start < len(norm_reply) and norm_reply[r_start] == " ":
                r_start += 1
            r_end, i_end = hit + anchor_len, pos + anchor_len
            while (
                r_end < len(norm_reply)
                and i_end < len(norm_inbound)
                and norm_reply[r_end] == norm_inbound[i_end]
            ):
                r_end += 1
                i_end += 1

            match_len = r_end - r_start
            if match_len < anchor_len:
                search_from = hit + 1
                continue
            tail_remaining = len(norm_reply) - r_end
            orig_cut = reply_spans[r_start]
            at_boundary = orig_cut == 0 or trimmed[orig_cut - 1].isspace()
            is_trailing_paste = tail_remaining <= 160 or match_len >= 80
            if match_len >= 40 and at_boundary and is_trailing_paste:
                if best_hit is None or r_start < best_hit:
                    best_hit = r_start
            search_from = hit + 1
        if pos == max_start:
            break
        pos = min(max_start, pos + 10)

    if best_hit is None:
        return trimmed
    orig_cut = reply_spans[best_hit]
    return _strip_trailing_inline_headers(trimmed[:orig_cut])


def _first_name_from_display(display_name: str) -> str:
    cleaned = display_name.strip().strip('"').strip("'").strip()
    if not cleaned:
        return ""
    if "," in cleaned and "@" not in cleaned:
        right = cleaned.split(",", 1)[1].strip()
        if right:
            cleaned = right
    token = cleaned.split()[0] if cleaned.split() else ""
    token = token.strip("<>()\"',.:;")
    if not token or "@" in token or not any(ch.isalpha() for ch in token):
        return ""
    return token[0].upper() + token[1:]


def _derive_owner_first_name(from_names: Sequence[str], account_email: str) -> str:
    counts: Counter = Counter()
    for raw in from_names:
        first = _first_name_from_display(str(raw or ""))
        if first:
            counts[first] += 1
    if counts:
        return counts.most_common(1)[0][0]
    local = account_email.split("@", 1)[0].strip()
    parts = [p for p in re.split(r"[._+\-]+", local) if any(ch.isalpha() for ch in p)]
    if parts:
        tok = parts[0]
        return tok[0].upper() + tok[1:]
    return "Me"


def decode_prepared_authored_text(blob: bytes) -> str:
    if not blob or len(blob) < 8 or blob[:4] != b"MBZ1":
        return ""
    expected_len = int.from_bytes(blob[4:8], "big")
    if expected_len <= 0 or expected_len > 262144:
        return ""
    try:
        raw = zlib.decompress(blob[8:], -15)
    except zlib.error:
        return ""
    if len(raw) != expected_len:
        return ""
    try:
        obj = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return ""
    blocks = obj.get("text", {}).get("blocks", [])
    if not isinstance(blocks, list):
        return ""
    quote_start = obj.get("quoteStartsAt")
    if isinstance(quote_start, int) and 0 <= quote_start <= len(blocks):
        blocks = blocks[:quote_start]
    paragraphs: List[str] = []
    for block in blocks:
        if not isinstance(block, dict):
            continue
        kind = block.get("kind")
        kind_name = next(iter(kind.keys())) if isinstance(kind, dict) and kind else str(kind)
        if kind_name in ("quote", "fineprint"):
            continue
        runs = block.get("runs", [])
        if not isinstance(runs, list):
            continue
        line = "".join(str(r.get("text", "")) for r in runs if isinstance(r, dict))
        if line:
            paragraphs.append(line)
    return strip_residual_quoted_tail("\n".join(paragraphs))


def is_clean_voice_sample(text: str) -> bool:
    trimmed = text.strip()
    if not trimmed or len(trimmed) > 2000:
        return False
    if _BOILERPLATE_RE.search(trimmed) is not None:
        return False
    without_urls = _URL_STRIP_RE.sub(" ", trimmed)
    alpha_words = [
        tok for tok in re.split(r"[^0-9A-Za-z]+", without_urls) if any(ch.isalpha() for ch in tok)
    ]
    return len(alpha_words) >= 2


def _domain_of(address: str) -> Optional[str]:
    if "@" not in address:
        return None
    host = address.rsplit("@", 1)[-1].strip().lower()
    return host or None


def _normalized_dedupe_key(text: str) -> str:
    return " ".join(text.lower().split())


def _select_exemplars(candidates: Sequence[Dict], limit: int = 3, max_chars: int = 320) -> List[str]:
    has_substantive = any(word_count(item["text"]) >= 5 for item in candidates)
    picked: List[str] = []
    overflow_short: List[str] = []
    short_count = 0
    for item in candidates:
        clipped = clip_at_word_boundary(item["text"], max_chars)
        if not clipped:
            continue
        words = word_count(item["text"])
        if words <= 3 and has_substantive and short_count >= 1:
            overflow_short.append(clipped)
            continue
        if words <= 3:
            short_count += 1
        picked.append(clipped)
        if len(picked) == limit:
            return picked
    for extra in overflow_short:
        if len(picked) < limit:
            picked.append(extra)
    return picked


def build_recipient_voice_card(
    history_samples: Sequence[Dict],
    target_recipients: Sequence[str],
    owner_domains: Sequence[str],
    reference_date_millis: int,
    max_chars: int = 1400,
) -> Optional[Dict]:
    ordered = sorted(
        (s for s in history_samples if int(s["sent_at_millis"]) <= reference_date_millis and is_clean_voice_sample(s["text"])),
        key=lambda s: (-int(s["sent_at_millis"]), s["text"]),
    )
    seen = set()
    deduped: List[Dict] = []
    for item in ordered:
        key = _normalized_dedupe_key(item["text"])
        if key not in seen:
            seen.add(key)
            deduped.append(item)
    if len(deduped) < 3:
        return None

    direct_cutoff = DIRECT_LOOKBACK_DAYS * MILLIS_PER_DAY
    general_cutoff = GENERAL_LOOKBACK_DAYS * MILLIS_PER_DAY
    norm_targets = {a.strip().lower() for a in target_recipients if a.strip()}
    target_domains = {d for d in (_domain_of(a) for a in norm_targets) if d} - PUBLIC_MAIL_DOMAINS
    norm_owner_domains = {d.strip().lower() for d in owner_domains if d.strip()}

    direct = [
        s
        for s in deduped
        if max(0, reference_date_millis - int(s["sent_at_millis"])) <= direct_cutoff
        and not norm_targets.isdisjoint(s["recipients"])
    ]
    recent_general = [
        s
        for s in deduped
        if max(0, reference_date_millis - int(s["sent_at_millis"])) <= general_cutoff
    ]
    same_domain = [
        s
        for s in recent_general
        if target_domains
        and not target_domains.isdisjoint(
            ({d for d in (_domain_of(a) for a in s["recipients"]) if d} - PUBLIC_MAIL_DOMAINS)
        )
    ]

    if len(direct) >= 3:
        register = "directRecipient"
        pool = direct
    elif len(same_domain) >= 3:
        register = "sameDomain"
        pool = same_domain
    elif len(recent_general) >= 3:
        register = "external"
        pool = recent_general
    else:
        return None

    weighted_pairs = [
        (
            s["text"],
            math.pow(0.5, max(0.0, (reference_date_millis - int(s["sent_at_millis"])) / float(MILLIS_PER_DAY)) / RECENCY_HALF_LIFE_DAYS),
        )
        for s in pool
    ]
    metrics: VoiceProfileMetrics = compute_weighted_profile_metrics(weighted_pairs)

    exemplar_candidates: List[Dict] = []
    used_keys = set()
    for group in (direct, same_domain, recent_general):
        for item in group:
            k = _normalized_dedupe_key(item["text"])
            if k not in used_keys:
                used_keys.add(k)
                exemplar_candidates.append(item)
    exemplars = _select_exemplars(exemplar_candidates, limit=3, max_chars=320)

    shares_owner = bool(target_domains & norm_owner_domains)
    if register == "directRecipient":
        reg_label = "direct correspondent"
    elif register == "sameDomain":
        reg_label = "internal team" if shares_owner else "same organization"
    else:
        reg_label = "general owner style"

    guidance = format_voice_card_guidance(metrics, exemplars, register_label=reg_label, max_chars=max_chars)
    rules_only_guidance = format_voice_card_guidance(
        metrics,
        exemplars,
        register_label=reg_label,
        max_chars=min(max_chars, 650),
        include_exemplars=False,
    )
    return {
        "register": register,
        "metrics": asdict(metrics),
        "exemplars": exemplars,
        "guidance": guidance,
        "rules_only_guidance": rules_only_guidance,
    }


def _fetch_prepared_bodies(
    blobs_conn: sqlite3.Connection,
    account_email: str,
    gmail_ids: Sequence[str],
) -> Dict[str, str]:
    decoded: Dict[str, str] = {}
    unique_ids = list(dict.fromkeys(gmail_ids))
    for start in range(0, len(unique_ids), 200):
        chunk = unique_ids[start : start + 200]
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
            [account_email, *chunk],
        ).fetchall()
        for gid, blob in rows:
            text = decode_prepared_authored_text(blob)
            if text:
                decoded[str(gid)] = text
    return decoded


def _choose_account(idx_conn: sqlite3.Connection, requested_pk: Optional[int]) -> Tuple[int, str]:
    accounts = idx_conn.execute("SELECT account_pk, email FROM account ORDER BY account_pk").fetchall()
    if not accounts:
        raise RuntimeError("No accounts found in index.sqlite")
    if requested_pk is not None:
        for apk, email in accounts:
            if int(apk) == int(requested_pk):
                return int(apk), str(email).strip().lower()
        raise RuntimeError(f"Requested account_pk={requested_pk} not found")

    best_pk: Optional[int] = None
    best_email = ""
    best_score = -1
    for apk, email in accounts:
        row = idx_conn.execute(
            "SELECT label_pk FROM label WHERE account_pk = ? AND gmail_id = 'SENT' LIMIT 1",
            (apk,),
        ).fetchone()
        if not row:
            continue
        cnt = idx_conn.execute(
            """
            SELECT COUNT(*) FROM message_label ml
            JOIN message m ON m.msg_pk = ml.msg_pk
            WHERE ml.label_pk = ? AND m.vis = 0 AND m.fetch_state = 2 AND (m.flags & 1) != 0
            """,
            (row[0],),
        ).fetchone()[0]
        if int(cnt) > best_score:
            best_score = int(cnt)
            best_pk = int(apk)
            best_email = str(email).strip().lower()
    if best_pk is None:
        raise RuntimeError("No account with SENT messages found")
    return best_pk, best_email


def extract_from_cache(
    cache_dir: Path,
    out_dir: Path,
    account_pk: Optional[int] = None,
    train_count: int = 120,
    eval_count: int = 25,
    lookback_days: int = DIRECT_LOOKBACK_DAYS,
    min_reply_words: int = 4,
    max_inbound_chars: int = 1200,
    now_millis: Optional[int] = None,
) -> Dict:
    index_path = cache_dir / "index.sqlite"
    blobs_path = cache_dir / "blobs.sqlite"
    if not index_path.exists() or not blobs_path.exists():
        raise FileNotFoundError(f"Missing SQLite caches in {cache_dir}")

    out_dir.mkdir(parents=True, exist_ok=True)
    idx_conn = sqlite3.connect(f"file:{index_path}?mode=ro", uri=True, timeout=5.0)
    blobs_conn = sqlite3.connect(f"file:{blobs_path}?mode=ro", uri=True, timeout=5.0)
    try:
        chosen_pk, account_email = _choose_account(idx_conn, account_pk)
        sent_label = idx_conn.execute(
            "SELECT label_pk FROM label WHERE account_pk = ? AND gmail_id = 'SENT' LIMIT 1",
            (chosen_pk,),
        ).fetchone()
        if not sent_label:
            raise RuntimeError("SENT label missing for selected account")
        sent_label_pk = int(sent_label[0])
        msg_cols = {
            str(r[1]).lower()
            for r in idx_conn.execute("PRAGMA table_info(message)").fetchall()
        }
        has_from_name = "from_name" in msg_cols
        has_from_addr = "from_addr" in msg_cols
        sent_from_name_expr = "coalesce(m.from_name, '')" if has_from_name else "''"
        sent_from_addr_expr = "coalesce(m.from_addr, '')" if has_from_addr else "''"
        row_from_name_expr = "coalesce(from_name, '')" if has_from_name else "''"
        row_from_addr_expr = "coalesce(from_addr, '')" if has_from_addr else "''"

        fetch_limit = max(600, (train_count + eval_count) * 8 + 300)
        sent_rows = idx_conn.execute(
            f"""
            SELECT m.msg_pk, m.gmail_id, m.thread_pk, m.internal_date,
                   CASE WHEN length(m.recipients) <= 16384 THEN m.recipients END AS recipients,
                   substr(coalesce(m.subject, ''), 1, 160) AS subject,
                   {sent_from_name_expr} AS from_name,
                   {sent_from_addr_expr} AS from_addr
            FROM message_label ml
            JOIN message m ON m.msg_pk = ml.msg_pk
            WHERE ml.label_pk = ?
              AND m.vis = 0
              AND m.fetch_state = 2
              AND (m.flags & 1) != 0
            """,
            (sent_label_pk,),
        ).fetchall()
        if not sent_rows:
            raise RuntimeError("No fetched Sent messages available")

        owner_first_name = _derive_owner_first_name(
            [str(r[6] or "") for r in sent_rows],
            account_email,
        )
        effective_now = now_millis if now_millis is not None else max(int(r[3]) for r in sent_rows)
        max_age_ms = lookback_days * MILLIS_PER_DAY
        sent_rows = [r for r in sent_rows if max(0, effective_now - int(r[3])) <= max_age_ms]
        sent_rows.sort(key=lambda r: (-int(r[3]), -int(r[0])))
        sent_rows = sent_rows[:fetch_limit]

        sent_bodies = _fetch_prepared_bodies(blobs_conn, account_email, [str(r[1]) for r in sent_rows])

        clean_history: List[Dict] = []
        seen_reply_keys = set()
        paired_candidates: List[Dict] = []
        thread_ids_needed: List[str] = []

        for msg_pk, gid, thread_pk, internal_date, raw_recipients, subject, _, _ in sent_rows:
            gid_str = str(gid)
            reply_text = sent_bodies.get(gid_str)
            if not reply_text or not is_clean_voice_sample(reply_text):
                continue
            dedupe_key = _normalized_dedupe_key(reply_text)
            if dedupe_key in seen_reply_keys:
                continue
            seen_reply_keys.add(dedupe_key)

            recipients: List[str] = []
            if raw_recipients:
                try:
                    rec_obj = json.loads(raw_recipients)
                    combined = list(rec_obj.get("to") or []) + list(rec_obj.get("cc") or [])
                    seen_rec = set()
                    for addr in combined:
                        norm_addr = str(addr).strip().lower()
                        if norm_addr and norm_addr not in seen_rec:
                            seen_rec.add(norm_addr)
                            recipients.append(norm_addr)
                except json.JSONDecodeError:
                    recipients = []

            sample_entry: Dict = {
                "gmail_id": gid_str,
                "text": reply_text,
                "recipients": recipients,
                "sent_at_millis": int(internal_date),
                "is_reply": str(subject or "").strip().lower().startswith("re:"),
            }
            clean_history.append(sample_entry)

            if word_count(reply_text) < min_reply_words:
                continue
            prior_rows = idx_conn.execute(
                f"""
                SELECT gmail_id, internal_date, flags, {row_from_name_expr}, {row_from_addr_expr}, msg_pk
                FROM message
                WHERE thread_pk = ?
                  AND vis = 0
                  AND fetch_state = 2
                  AND internal_date < ?
                ORDER BY internal_date DESC, msg_pk DESC
                LIMIT 6
                """,
                (int(thread_pk), int(internal_date)),
            ).fetchall()
            inbound_row = next((r for r in prior_rows if (int(r[2]) & 1) == 0), None)
            if inbound_row is None:
                inbound_row = idx_conn.execute(
                    f"""
                    SELECT gmail_id, internal_date, flags, {row_from_name_expr}, {row_from_addr_expr}, msg_pk
                    FROM message
                    WHERE thread_pk = ?
                      AND vis = 0
                      AND fetch_state = 2
                      AND (flags & 1) = 0
                      AND internal_date < ?
                    ORDER BY internal_date DESC, msg_pk DESC
                    LIMIT 1
                    """,
                    (int(thread_pk), int(internal_date)),
                ).fetchone()
            if not inbound_row:
                continue

            prior_gid = str(inbound_row[0])
            prior_context_rows = list(prior_rows[:3])
            if all(str(r[0]) != prior_gid for r in prior_context_rows):
                prior_context_rows = (prior_context_rows[:2] + [inbound_row])
            prior_context_rows.sort(key=lambda r: (int(r[1]), int(r[5])))

            sender_name = str(inbound_row[3] or "").strip()
            sender_email = str(inbound_row[4] or "").strip().lower()
            if not sender_email and recipients:
                sender_email = recipients[0]

            thread_ids_needed.append(prior_gid)
            for pr in prior_context_rows:
                thread_ids_needed.append(str(pr[0]))

            paired_candidates.append(
                {
                    "id": gid_str,
                    "inbound_gmail_id": prior_gid,
                    "recipient": recipients[0] if recipients else sender_email,
                    "recipients": recipients,
                    "sender_name": sender_name,
                    "sender_email": sender_email,
                    "owner_first_name": owner_first_name,
                    "subject": str(subject or "").strip(),
                    "reply": reply_text,
                    "createdAtMillis": int(internal_date),
                    "_prior_context_rows": prior_context_rows,
                    "_sample_entry": sample_entry,
                }
            )

        thread_bodies = _fetch_prepared_bodies(
            blobs_conn,
            account_email,
            list(dict.fromkeys(thread_ids_needed)),
        )

        valid_pairs: List[Dict] = []
        for item in paired_candidates:
            sample_entry = item.pop("_sample_entry")
            prior_context_rows = item.pop("_prior_context_rows")
            inbound_raw = thread_bodies.get(item["inbound_gmail_id"], "").strip()
            if not inbound_raw:
                continue
            cleaned_reply = strip_inline_inbound_paste(item["reply"], inbound_raw)
            if not cleaned_reply or not is_clean_voice_sample(cleaned_reply) or word_count(cleaned_reply) < min_reply_words:
                sample_entry["_drop"] = True
                continue
            item["reply"] = cleaned_reply
            sample_entry["text"] = cleaned_reply

            inbound_clipped = clip_at_word_boundary(inbound_raw, max_inbound_chars)
            if word_count(inbound_clipped) < 3:
                continue

            thread_messages: List[Dict] = []
            for pr_gid, pr_date, pr_flags, pr_name, pr_addr, _ in prior_context_rows:
                pr_body = thread_bodies.get(str(pr_gid), "").strip()
                if not pr_body:
                    continue
                is_from_me = (int(pr_flags) & 1) != 0
                pr_name_str = str(pr_name or "").strip()
                pr_addr_str = str(pr_addr or "").strip().lower()
                if is_from_me:
                    pr_sender = pr_name_str or owner_first_name or account_email
                else:
                    pr_sender = pr_name_str or pr_addr_str or item["sender_email"] or "Sender"
                thread_messages.append(
                    {
                        "gmail_id": str(pr_gid),
                        "sender": pr_sender,
                        "sender_email": pr_addr_str or (account_email if is_from_me else item["sender_email"]),
                        "is_from_me": is_from_me,
                        "sent_at_millis": int(pr_date),
                        "body": clip_at_word_boundary(pr_body, 600),
                    }
                )
            item["thread_messages"] = thread_messages[-3:]
            item["inbound"] = inbound_clipped
            valid_pairs.append(item)

        clean_history = [s for s in clean_history if not s.get("_drop")]

        if len(valid_pairs) < eval_count + 10:
            raise RuntimeError(
                f"Only {len(valid_pairs)} clean Sent/inbound pairs extracted; need at least {eval_count + 10}"
            )

        eval_pairs = valid_pairs[:eval_count]
        min_eval_ms = min(p["createdAtMillis"] for p in eval_pairs)

        pre_eval_pairs = [p for p in valid_pairs[eval_count:] if p["createdAtMillis"] < min_eval_ms]
        train_pairs = pre_eval_pairs[:train_count]
        pre_eval_sent = [s for s in clean_history if s["sent_at_millis"] < min_eval_ms][:300]

        owner_domains = [d for d in (_domain_of(account_email),) if d and d not in PUBLIC_MAIL_DOMAINS]

        for idx, ev in enumerate(eval_pairs):
            card = build_recipient_voice_card(
                history_samples=pre_eval_sent,
                target_recipients=ev["recipients"],
                owner_domains=owner_domains,
                reference_date_millis=ev["createdAtMillis"],
                max_chars=1400,
            )
            ev["eval_id"] = f"real-eval-{idx + 1:02d}"
            ev["register"] = card["register"] if card else "external"
            ev["voice_card_guidance"] = card["guidance"] if card else ""
            ev["voice_card_rules_only"] = card["rules_only_guidance"] if card else ""
            ev["voice_card_metrics"] = card["metrics"] if card else None

        overall_profile = build_recipient_voice_card(
            history_samples=pre_eval_sent,
            target_recipients=[],
            owner_domains=owner_domains,
            reference_date_millis=min_eval_ms,
            max_chars=1400,
        )
        if overall_profile is None:
            fallback_metrics = compute_weighted_profile_metrics([(s["text"], 1.0) for s in pre_eval_sent])
            overall_metrics_dict = asdict(fallback_metrics)
        else:
            overall_metrics_dict = overall_profile["metrics"]

        for idx, tr in enumerate(train_pairs):
            card = build_recipient_voice_card(
                history_samples=pre_eval_sent,
                target_recipients=tr["recipients"],
                owner_domains=owner_domains,
                reference_date_millis=min_eval_ms,
                max_chars=1400,
            )
            tr["train_id"] = f"real-train-{idx + 1:03d}"
            tr["register"] = card["register"] if card else "external"

        (out_dir / "eval_raw.jsonl").write_text(
            "\n".join(json.dumps(x, sort_keys=True) for x in eval_pairs) + "\n",
            encoding="utf-8",
        )
        (out_dir / "train_raw.jsonl").write_text(
            "\n".join(json.dumps(x, sort_keys=True) for x in train_pairs) + "\n",
            encoding="utf-8",
        )
        (out_dir / "pre_eval_sent.jsonl").write_text(
            "\n".join(json.dumps(x, sort_keys=True) for x in pre_eval_sent) + "\n",
            encoding="utf-8",
        )
        (out_dir / "pre_eval_profile.json").write_text(
            json.dumps(overall_metrics_dict, indent=2, sort_keys=True),
            encoding="utf-8",
        )

        summary = {
            "account_pk": chosen_pk,
            "owner_first_name": owner_first_name,
            "clean_sent_total": len(clean_history),
            "valid_reply_pairs_total": len(valid_pairs),
            "train_count": len(train_pairs),
            "eval_count": len(eval_pairs),
            "pre_eval_sent_count": len(pre_eval_sent),
            "min_eval_millis": min_eval_ms,
            "max_train_millis": max((p["createdAtMillis"] for p in train_pairs), default=0),
            "owner_pre_eval_metrics": overall_metrics_dict,
        }
        (out_dir / "extract_summary.json").write_text(
            json.dumps(summary, indent=2, sort_keys=True),
            encoding="utf-8",
        )
        return summary
    finally:
        idx_conn.close()
        blobs_conn.close()
