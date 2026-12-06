from dataclasses import dataclass
import math
import re
from typing import Dict, Iterable, List, Optional, Sequence


@dataclass(frozen=True)
class AICliche:
    code: str
    display_label: str
    pattern: str
    penalty: float
    is_hard: bool
    personalizable: bool


@dataclass(frozen=True)
class Violation:
    code: str
    is_hard: bool
    penalty: float


@dataclass(frozen=True)
class VoiceEvaluation:
    score: float
    passed_hard_checks: bool
    violations: List[Violation]


@dataclass(frozen=True)
class VoiceProfileMetrics:
    sample_count: int
    median_word_count: int
    p75_word_count: int
    greeting_rate: float
    top_greetings: List[str]
    lowercase_start_rate: float
    contraction_rate: float
    em_dash_rate: float
    observed_cliche_rates: Dict[str, float]


AI_CLICHES: List[AICliche] = [
    AICliche(
        code="leaked_header",
        display_label="email header lines",
        pattern=r"(?m)^\s*(?:subject|cc|bcc|to|from):",
        penalty=1.0,
        is_hard=True,
        personalizable=False,
    ),
    AICliche(
        code="template_placeholder",
        display_label="bracketed placeholders",
        pattern=r"\[(?:your |recipient |sender |insert |date|time|name|link|company|details)[^\]]*\]",
        penalty=1.0,
        is_hard=True,
        personalizable=False,
    ),
    AICliche(
        code="meta_preamble",
        display_label="draft preamble",
        pattern=r"^(?:(?:sure|certainly|of course)[,!:]*\s+)?here(?:'s|’s| is) (?:a |the |your )?(?:draft|reply|email|response)\b",
        penalty=1.0,
        is_hard=True,
        personalizable=False,
    ),
    AICliche(
        code="hope_this_finds_you_well",
        display_label='"hope this finds you well"',
        pattern=r"hope this (?:email |message |note )?finds you well|hope you(?:'re|’re| are) doing well|hope your week is going well",
        penalty=0.25,
        is_hard=False,
        personalizable=True,
    ),
    AICliche(
        code="thank_you_for_reaching_out",
        display_label='"thank you for reaching out"',
        pattern=r"thank(?:s| you) (?:so much )?for reaching out",
        penalty=0.20,
        is_hard=False,
        personalizable=True,
    ),
    AICliche(
        code="dont_hesitate",
        display_label='"don\'t hesitate to reach out"',
        pattern=r"please (?:do not|don't|don’t) hesitate to|feel free to reach out if you have any (?:further )?questions|let me know if you need anything else",
        penalty=0.20,
        is_hard=False,
        personalizable=True,
    ),
    AICliche(
        code="happy_to_help",
        display_label='"happy to help"',
        pattern=r"i(?:'d|’d| would) be (?:more than )?happy to|happy to help with that",
        penalty=0.20,
        is_hard=False,
        personalizable=True,
    ),
    AICliche(
        code="circling_back",
        display_label='"circle back / touch base"',
        pattern=r"just (?:wanted to )?(?:circle back|touch base)",
        penalty=0.15,
        is_hard=False,
        personalizable=True,
    ),
    AICliche(
        code="sycophantic_opener",
        display_label='"great question / absolutely"',
        pattern=r"^(?:great question|that(?:'s|’s) a great (?:point|question)|i completely understand|absolutely)[,!.]",
        penalty=0.20,
        is_hard=False,
        personalizable=True,
    ),
    AICliche(
        code="ai_antithesis",
        display_label='"it\'s not X, it\'s Y" framing',
        pattern=r"\b(?:it(?:'s|’s| is)|that(?:'s|’s| is))\s+not\s+[^.!?\n]{2,65}[.,;:\n]+\s*(?:it(?:'s|’s| is)|that(?:'s|’s| is))\b|\bnot\s+just\s+about\s+[^.!?\n]{2,55}[.,;:\n]+\s*(?:it(?:'s|’s| is)\s+)?about\b",
        penalty=0.20,
        is_hard=False,
        personalizable=True,
    ),
    AICliche(
        code="ai_buzzword",
        display_label="AI buzzwords",
        pattern=r"\b(?:delve|tapestry|seamlessly|game[- ]changer|paradigm shift|in today(?:'s|’s) fast[- ]paced)\b",
        penalty=0.25,
        is_hard=False,
        personalizable=True,
    ),
    AICliche(
        code="self_qa_crutch",
        display_label="rhetorical Q&A / label headers",
        pattern=r"(?:^|\n)\s*why\?\s+because\b|(?:^|\n)\s*(?:verdict|takeaway|tl;?dr)\s*:\s",
        penalty=0.20,
        is_hard=False,
        personalizable=True,
    ),
    AICliche(
        code="em_dash",
        display_label="em-dashes (—)",
        pattern=r"—",
        penalty=0.15,
        is_hard=False,
        personalizable=True,
    ),
]

_COMPILED_CLICHES = [
    (cliche, re.compile(cliche.pattern, re.IGNORECASE | re.MULTILINE)) for cliche in AI_CLICHES
]

_EXPLICIT_RECAP_RE = re.compile(
    r"^(?:regarding|re:|about) your (?:question|message|email|note) about\b|you mentioned that\b",
    re.IGNORECASE,
)

_FORMAL_GREETING_RE = re.compile(r"^\s*(?:dear|hello)\b", re.IGNORECASE)

_CONTRACTION_RE = re.compile(
    r"\b(?:i|you|we|they|he|she|it|that|there|what|who|don|doesn|didn|won|wouldn|can|couldn|shouldn|isn|aren|wasn|weren|haven|hasn|hadn|let)['’](?:m|re|ve|ll|d|s|t)\b",
    re.IGNORECASE,
)

_GREETING_RULES = [
    ("Good morning", re.compile(r"^good\s+morning\b", re.IGNORECASE)),
    ("Good afternoon", re.compile(r"^good\s+afternoon\b", re.IGNORECASE)),
    ("Hi team", re.compile(r"^hi\s+team\b", re.IGNORECASE)),
    ("Hi all", re.compile(r"^hi\s+(?:all|everyone|folks)\b", re.IGNORECASE)),
    ("Hey team", re.compile(r"^hey\s+team\b", re.IGNORECASE)),
    ("Hey all", re.compile(r"^hey\s+(?:all|everyone|folks)\b", re.IGNORECASE)),
    ("Morning", re.compile(r"^morning\b(?=[,!\s]|$)", re.IGNORECASE)),
    ("Hi", re.compile(r"^hi\b", re.IGNORECASE)),
    ("Hey", re.compile(r"^hey\b", re.IGNORECASE)),
    ("Hello", re.compile(r"^hello\b", re.IGNORECASE)),
    ("Dear", re.compile(r"^dear\b", re.IGNORECASE)),
]

STOP_WORDS = frozenset({
    "about", "after", "again", "already", "also", "been", "before", "being",
    "between", "could", "does", "doing", "from", "have", "here", "into",
    "just", "know", "like", "make", "more", "need", "only", "other", "please",
    "should", "some", "thank", "thanks", "that", "their", "them", "then",
    "there", "these", "they", "this", "time", "very", "want", "were", "what",
    "when", "where", "which", "while", "will", "with", "would", "your",
})

_FACT_URL_RE = re.compile(r"https?://[^\s<>\"')\]]+", re.IGNORECASE)
_FACT_EMAIL_RE = re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b")
_FACT_CURRENCY_RE = re.compile(r"[$€£]\d[\d,]*(?:\.\d+)?")
_FACT_TIME_RE = re.compile(r"\b\d{1,2}(?::\d{2})\s*(?:am|pm)\b|\b\d{1,2}\s*(?:am|pm)\b", re.IGNORECASE)


def word_count(text: str) -> int:
    return len(text.split())


def alnum_tokens(text: str) -> List[str]:
    tokens: List[str] = []
    current: List[str] = []
    for ch in text.lower():
        if ch.isalnum():
            current.append(ch)
        elif current:
            tokens.append("".join(current))
            current.clear()
    if current:
        tokens.append("".join(current))
    return tokens


def has_meta_preamble(draft: str) -> bool:
    trimmed = draft.strip()
    for cliche, compiled in _COMPILED_CLICHES:
        if cliche.code == "meta_preamble":
            return compiled.search(trimmed) is not None
    return False


SINGLE_CHAR_RUN_RE = re.compile(r"([0-9A-Za-z])\1{9,}")
SHORT_CHUNK_LOOP_RE = re.compile(r"([0-9A-Za-z][^.\n]{1,15})\1{3,}")


def has_word_salad_loop(draft: str) -> bool:
    if SINGLE_CHAR_RUN_RE.search(draft) or SHORT_CHUNK_LOOP_RE.search(draft):
        return True
    tokens = alnum_tokens(draft)
    if len(tokens) < 9:
        return False
    counts: Dict[str, int] = {}
    for index in range(len(tokens) - 2):
        trigram = f"{tokens[index]} {tokens[index + 1]} {tokens[index + 2]}"
        next_count = counts.get(trigram, 0) + 1
        if next_count >= 3:
            return True
        counts[trigram] = next_count
    return False


def _sentences(text: str) -> List[str]:
    parts = re.split(r"[.!?\n]+", text)
    return [part.strip() for part in parts if part.strip()]


def _distinctive_content_words(text: str) -> set:
    return {
        token
        for token in alnum_tokens(text)
        if len(token) >= 4 and token not in STOP_WORDS
    }


def has_inbound_recap(draft: str, inbound_text: str) -> bool:
    opening_sentences = _sentences(draft)[:2]
    if not opening_sentences:
        return False
    inbound_opening = " ".join(_sentences(inbound_text)[:2])
    inbound_words = _distinctive_content_words(inbound_opening)
    for raw_sentence in opening_sentences:
        trimmed = raw_sentence.strip()
        if not trimmed:
            continue
        if _EXPLICIT_RECAP_RE.search(trimmed) is not None:
            return True
        draft_words = _distinctive_content_words(trimmed)
        if len(draft_words) < 5 or not inbound_words:
            continue
        overlap = len(draft_words.intersection(inbound_words))
        if overlap >= 5 and (overlap / len(draft_words)) >= 0.50:
            return True
    return False


def has_formal_greeting(text: str) -> bool:
    return _FORMAL_GREETING_RE.search(text.strip()) is not None


def starts_lowercase(text: str) -> bool:
    for ch in text:
        if not ch.isspace():
            return ch.islower()
    return False


def detected_greeting(text: str) -> Optional[str]:
    first_line = text.splitlines()[0].strip() if text.splitlines() else text.strip()
    if not first_line:
        return None
    for label, pattern in _GREETING_RULES:
        if pattern.search(first_line) is not None:
            return label
    return None


def evaluate(
    draft: str,
    inbound_text: str,
    profile_metrics: Optional[VoiceProfileMetrics] = None,
) -> VoiceEvaluation:
    trimmed = draft.strip()
    if not trimmed:
        return VoiceEvaluation(
            score=0.0,
            passed_hard_checks=False,
            violations=[Violation(code="empty_draft", is_hard=True, penalty=1.0)],
        )

    violations: List[Violation] = []

    if has_word_salad_loop(trimmed):
        violations.append(Violation(code="word_salad_loop", is_hard=True, penalty=1.0))

    for cliche, compiled in _COMPILED_CLICHES:
        if compiled.search(trimmed) is None:
            continue
        if cliche.personalizable and profile_metrics is not None:
            observed = (
                profile_metrics.em_dash_rate
                if cliche.code == "em_dash"
                else profile_metrics.observed_cliche_rates.get(cliche.code, 0.0)
            )
            if observed >= 0.05:
                continue
        violations.append(
            Violation(code=cliche.code, is_hard=cliche.is_hard, penalty=cliche.penalty)
        )

    draft_words = word_count(trimmed)
    inbound_words = word_count(inbound_text)

    if profile_metrics is not None and profile_metrics.median_word_count <= 45:
        threshold = max(profile_metrics.p75_word_count * 2, inbound_words * 2, 75)
        if draft_words > threshold:
            denom = max(1, max(profile_metrics.p75_word_count, inbound_words))
            ratio = draft_words / denom
            penalty = 0.40 if ratio > 3.0 else 0.25
            violations.append(Violation(code="length_inflation", is_hard=False, penalty=penalty))

    if has_inbound_recap(trimmed, inbound_text):
        violations.append(Violation(code="inbound_recap", is_hard=False, penalty=0.20))

    if profile_metrics is not None and profile_metrics.greeting_rate < 0.15:
        if _FORMAL_GREETING_RE.search(trimmed) is not None:
            violations.append(
                Violation(code="formal_greeting_mismatch", is_hard=False, penalty=0.15)
            )

    passed_hard = not any(v.is_hard for v in violations)
    score = (
        max(0.0, 1.0 - sum(v.penalty for v in violations))
        if passed_hard
        else 0.0
    )
    return VoiceEvaluation(
        score=score,
        passed_hard_checks=passed_hard,
        violations=violations,
    )


def retry_hint(evaluation: VoiceEvaluation) -> Optional[str]:
    codes = [v.code for v in evaluation.violations]
    direct_hints = (
        ("self_addressed", "address the recipient rather than the owner's own name"),
        ("leaked_header", "omit email header lines like Subject:"),
        ("template_placeholder", "do not use bracketed placeholders"),
        ("meta_preamble", "output only the reply text with no preamble"),
        ("length_inflation", "keep it shorter and closer to the owner's typical length"),
        ("inbound_recap", "answer directly without summarizing the incoming email"),
        ("formal_greeting_mismatch", "omit formal greetings like Dear or Hello"),
    )
    non_cliche_hard = {"empty_draft", "word_salad_loop"}
    guidance: List[str] = []
    handled = set(non_cliche_hard)
    for code, hint in direct_hints:
        handled.add(code)
        if code in codes:
            guidance.append(hint)

    cliche_labels = {c.code: c.display_label for c in AI_CLICHES}
    avoided: List[str] = []
    seen_avoided = set()
    for code in codes:
        if code in handled or code in seen_avoided:
            continue
        seen_avoided.add(code)
        avoided.append(cliche_labels.get(code, code))
    if avoided:
        guidance.append("avoid " + ", ".join(avoided))
    if not guidance:
        return None
    sentence = "Rewrite so you " + "; ".join(guidance) + "."
    if len(sentence) <= 220:
        return sentence
    return sentence[:220].rsplit(" ", 1)[0].rstrip() or sentence[:220]


def is_self_addressed(draft: str, owner_first: str, sender_first: str = "") -> bool:
    owner = (owner_first or "").strip()
    if len(owner) < 2 or not any(ch.isalpha() for ch in owner):
        return False
    if sender_first and owner.lower() == sender_first.strip().lower():
        return False
    first_line = draft.lstrip().splitlines()[0].strip() if draft.strip() else ""
    if not first_line:
        return False
    pattern = rf"^(?:(?:hi|hey|hello|dear)\s+)?{re.escape(owner)}(?:[,!:\s.]|$)"
    return re.match(pattern, first_line, flags=re.IGNORECASE) is not None


def has_contraction(text: str) -> bool:
    return _CONTRACTION_RE.search(text) is not None


def normalized_edit_ratio(generated: str, final_sent: str) -> float:
    lhs = alnum_tokens(generated)
    rhs = alnum_tokens(final_sent)
    max_len = max(len(lhs), len(rhs))
    if max_len == 0:
        return 0.0
    previous = list(range(len(rhs) + 1))
    current = [0] * (len(rhs) + 1)
    for i, left_tok in enumerate(lhs):
        current[0] = i + 1
        for j, right_tok in enumerate(rhs):
            cost = 0 if left_tok == right_tok else 1
            current[j + 1] = min(
                previous[j + 1] + 1,
                current[j] + 1,
                previous[j] + cost,
            )
        previous, current = current, previous
    return previous[len(rhs)] / float(max_len)


def _weighted_quantile_int(pairs: Sequence[tuple[int, float]], quantile: float) -> int:
    if not pairs:
        return 0
    ordered = sorted(pairs, key=lambda item: item[0])
    total = sum(w for _, w in ordered)
    if total <= 0:
        return ordered[len(ordered) // 2][0]
    target = quantile * total
    cumulative = 0.0
    for val, w in ordered:
        cumulative += w
        if cumulative + 1e-12 >= target:
            return val
    return ordered[-1][0]


def compute_weighted_profile_metrics(
    weighted_samples: Sequence[tuple[str, float]],
) -> VoiceProfileMetrics:
    cleaned = [(s.strip(), float(w)) for s, w in weighted_samples if s.strip() and w > 0]
    if not cleaned:
        return VoiceProfileMetrics(
            sample_count=0,
            median_word_count=0,
            p75_word_count=0,
            greeting_rate=0.0,
            top_greetings=[],
            lowercase_start_rate=0.0,
            contraction_rate=0.0,
            em_dash_rate=0.0,
            observed_cliche_rates={},
        )
    word_pairs = [(word_count(text), w) for text, w in cleaned]
    median_words = _weighted_quantile_int(word_pairs, 0.5)
    p75_words = _weighted_quantile_int(word_pairs, 0.75)

    total = sum(w for _, w in cleaned)
    greeting_weight = 0.0
    greeting_freq: Dict[str, float] = {}
    lowercase_weight = 0.0
    contraction_weight = 0.0
    em_dash_weight = 0.0
    cliche_weights: Dict[str, float] = {}

    for text, w in cleaned:
        g = detected_greeting(text)
        if g is not None:
            greeting_weight += w
            greeting_freq[g] = greeting_freq.get(g, 0.0) + w
        if starts_lowercase(text):
            lowercase_weight += w
        if has_contraction(text):
            contraction_weight += w
        if "—" in text:
            em_dash_weight += w
        for cliche, compiled in _COMPILED_CLICHES:
            if compiled.search(text) is not None:
                cliche_weights[cliche.code] = cliche_weights.get(cliche.code, 0.0) + w

    top_greetings = [
        k
        for k, _ in sorted(
            ((k, v) for k, v in greeting_freq.items() if (v / total) >= 0.15),
            key=lambda kv: (-round(kv[1], 12), kv[0]),
        )[:2]
    ]
    rates = {
        cliche.code: cliche_weights.get(cliche.code, 0.0) / total
        for cliche in AI_CLICHES
    }
    return VoiceProfileMetrics(
        sample_count=len(cleaned),
        median_word_count=median_words,
        p75_word_count=p75_words,
        greeting_rate=greeting_weight / total,
        top_greetings=top_greetings,
        lowercase_start_rate=lowercase_weight / total,
        contraction_rate=contraction_weight / total,
        em_dash_rate=em_dash_weight / total,
        observed_cliche_rates=rates,
    )


def compute_profile_metrics(samples: Sequence[str]) -> VoiceProfileMetrics:
    return compute_weighted_profile_metrics([(s, 1.0) for s in samples])


def format_voice_card_guidance(
    metrics: VoiceProfileMetrics,
    exemplars: Sequence[str],
    register_label: str = "direct correspondent",
    max_chars: int = 1400,
    include_exemplars: bool = True,
) -> str:
    habit_parts: List[str] = []
    if metrics.greeting_rate < 0.15:
        habit_parts.append("usually omits greetings")
    elif metrics.top_greetings:
        habit_parts.append(
            "typical greeting: " + ", ".join(metrics.top_greetings) + ' <Name> (use recipient first name; avoid bare "Hi.")'
        )
    else:
        habit_parts.append("uses brief greetings")
    if metrics.contraction_rate >= 0.40:
        habit_parts.append("uses contractions")
    if metrics.lowercase_start_rate >= 0.50:
        habit_parts.append("often begins lowercase")

    avoided = [
        cliche.display_label
        for cliche in AI_CLICHES
        if cliche.personalizable and metrics.observed_cliche_rates.get(cliche.code, 0.0) < 0.05
    ][:6]

    lines = [
        f"Owner voice ({register_label}): typical length {metrics.median_word_count}-{metrics.p75_word_count} words; {'; '.join(habit_parts)}."
    ]
    if avoided:
        lines.append("Avoid: " + ", ".join(avoided) + ".")

    if include_exemplars and exemplars:
        header = "Owner voice reference (style only; never copy facts, dates, links, or commitments from these examples):"
        candidate_lines = lines + [header]
        for exemplar in exemplars[:3]:
            single_line = " ".join(exemplar.split())[:320]
            entry = f"- {single_line}"
            trial = "\n".join(candidate_lines + [entry])
            if len(trial) <= max_chars:
                candidate_lines.append(entry)
        if len(candidate_lines) > len(lines) + 1:
            lines = candidate_lines

    return "\n".join(lines)[:max_chars]


def extract_grounding_facts(text: str) -> set:
    facts = set()
    for regex in (_FACT_URL_RE, _FACT_EMAIL_RE, _FACT_CURRENCY_RE):
        for match in regex.findall(text):
            facts.add(match.strip().lower())
    for match in _FACT_TIME_RE.findall(text):
        facts.add(re.sub(r"\s+", "", match).lower())
    return facts


def count_ungrounded_facts(
    draft: str,
    allowed_sources: Iterable[str],
    forbidden_sources: Iterable[str] = (),
) -> int:
    draft_facts = extract_grounding_facts(draft)
    if not draft_facts:
        return 0
    allowed = set()
    for src in allowed_sources:
        allowed.update(extract_grounding_facts(src))
    forbidden = set()
    for src in forbidden_sources:
        forbidden.update(extract_grounding_facts(src))
    leaks = 0
    for fact in draft_facts:
        if fact in forbidden and fact not in allowed:
            leaks += 1
        elif fact not in allowed:
            leaks += 1
    return leaks
