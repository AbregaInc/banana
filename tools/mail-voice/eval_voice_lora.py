import argparse
import json
import math
from pathlib import Path
import time
from typing import Dict, List, Optional

import mlx.core as mx
import mlx_lm
from mlx_lm.sample_utils import make_sampler

from kto_math import load_jsonl_dicts
from train_voice_lora import format_chat_prompt
from voice_gate import (
    VoiceProfileMetrics,
    count_ungrounded_facts,
    evaluate as gate_evaluate,
    has_formal_greeting,
    has_inbound_recap,
    starts_lowercase,
    word_count,
)


def load_voice_profile_from_card(card: Dict) -> tuple[VoiceProfileMetrics, str]:
    raw = card["metrics"]
    metrics = VoiceProfileMetrics(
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
    return metrics, str(card["guidance"])


def parse_tool_json(text: str) -> Optional[Dict]:
    stripped = text.strip()
    if stripped.startswith("```"):
        lines = [line for line in stripped.splitlines() if not line.strip().startswith("```")]
        stripped = "\n".join(lines).strip()
    try:
        obj = json.loads(stripped)
    except json.JSONDecodeError:
        start = stripped.find("{")
        end = stripped.rfind("}")
        if start < 0 or end <= start:
            return None
        try:
            obj = json.loads(stripped[start : end + 1])
        except json.JSONDecodeError:
            return None
    if not isinstance(obj, dict):
        return None
    if not isinstance(obj.get("tool"), str) or not isinstance(obj.get("args"), dict):
        return None
    return obj


def generate_reply(model, tokenizer, system: str, user: str, max_tokens: int = 160) -> str:
    prompt = format_chat_prompt(tokenizer, system, user)
    sampler = make_sampler(temp=0.0)
    return mlx_lm.generate(
        model,
        tokenizer,
        prompt=prompt,
        max_tokens=max_tokens,
        sampler=sampler,
        verbose=False,
    ).strip()


def evaluate_condition(
    name: str,
    model_path: str,
    adapter_path: Optional[Path],
    eval_emails: List[Dict],
    eval_tools: List[Dict],
    profile_metrics: VoiceProfileMetrics,
    voice_guidance: Optional[str],
) -> Dict:
    t0 = time.perf_counter()
    if adapter_path is not None:
        model, tokenizer = mlx_lm.load(model_path, adapter_path=str(adapter_path))
    else:
        model, tokenizer = mlx_lm.load(model_path)

    gate_clean = 0
    hard_passed = 0
    scores: List[float] = []
    cliche_hits = 0
    recap_hits = 0
    lowercase_hits = 0
    formal_greeting_hits = 0
    word_counts: List[int] = []
    grounding_leak_total = 0
    expected_fact_hits = 0
    sample_outputs: List[Dict] = []

    for row in eval_emails:
        base_system = str(row["system"])
        system = f"{base_system}\n\n{voice_guidance}" if voice_guidance else base_system
        draft = generate_reply(model, tokenizer, system, str(row["prompt"]), max_tokens=160)
        ev = gate_evaluate(draft, inbound_text=str(row["inbound"]), profile_metrics=profile_metrics)
        scores.append(ev.score)
        if ev.passed_hard_checks:
            hard_passed += 1
        if ev.passed_hard_checks and not ev.violations:
            gate_clean += 1
        violation_codes = {v.code for v in ev.violations}
        if violation_codes - {"length_inflation", "inbound_recap", "formal_greeting_mismatch", "empty_draft", "word_salad_loop"}:
            cliche_hits += 1
        if has_inbound_recap(draft, str(row["inbound"])):
            recap_hits += 1
        if starts_lowercase(draft):
            lowercase_hits += 1
        if has_formal_greeting(draft):
            formal_greeting_hits += 1
        word_counts.append(word_count(draft))
        grounding_leak_total += count_ungrounded_facts(
            draft,
            allowed_sources=(str(row["inbound"]), str(row["spark"])),
            forbidden_sources=row.get("forbidden_facts", []),
        )
        expected = [str(f).lower() for f in row.get("expected_facts", [])]
        lowered = draft.lower()
        if all(fact in lowered for fact in expected):
            expected_fact_hits += 1
        if len(sample_outputs) < 4:
            sample_outputs.append(
                {
                    "id": row["id"],
                    "draft": draft,
                    "score": round(ev.score, 3),
                    "violations": [v.code for v in ev.violations],
                }
            )

    tool_valid_json = 0
    tool_exact_name = 0
    for tool_row in eval_tools:
        raw_out = generate_reply(model, tokenizer, str(tool_row["system"]), str(tool_row["prompt"]), max_tokens=120)
        parsed = parse_tool_json(raw_out)
        if parsed is not None:
            tool_valid_json += 1
            if parsed["tool"] == tool_row["expected_tool"]:
                tool_exact_name += 1

    n_emails = max(1, len(eval_emails))
    n_tools = max(1, len(eval_tools))
    sorted_words = sorted(word_counts)
    mid = len(sorted_words) // 2
    median_words = sorted_words[mid] if sorted_words else 0
    del model
    mx.clear_cache()

    return {
        "condition": name,
        "adapter_path": str(adapter_path) if adapter_path else None,
        "wall_seconds": round(time.perf_counter() - t0, 3),
        "email_count": len(eval_emails),
        "hard_pass_rate": round(hard_passed / n_emails, 4),
        "clean_gate_pass_rate": round(gate_clean / n_emails, 4),
        "mean_gate_score": round(sum(scores) / n_emails, 4),
        "cliche_rate": round(cliche_hits / n_emails, 4),
        "recap_rate": round(recap_hits / n_emails, 4),
        "lowercase_start_rate": round(lowercase_hits / n_emails, 4),
        "formal_greeting_rate": round(formal_greeting_hits / n_emails, 4),
        "median_word_count": median_words,
        "grounding_leak_count": grounding_leak_total,
        "expected_fact_match_rate": round(expected_fact_hits / n_emails, 4),
        "tool_json_valid_rate": round(tool_valid_json / n_tools, 4),
        "tool_exact_name_rate": round(tool_exact_name / n_tools, 4),
        "sample_outputs": sample_outputs,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="A/B benchmark for Base vs Track 1 Voice Card vs Stage-1 SFT LoRA vs Stage-2 KTO LoRA.")
    parser.add_argument("--model", required=True)
    parser.add_argument("--eval-emails", type=Path, required=True)
    parser.add_argument("--eval-tools", type=Path, required=True)
    parser.add_argument("--voice-card", type=Path, required=True)
    parser.add_argument("--sft-adapter", type=Path, default=None)
    parser.add_argument("--kto-adapter", type=Path, default=None)
    parser.add_argument("--out-report", type=Path, required=True)
    args = parser.parse_args()

    eval_emails = load_jsonl_dicts(args.eval_emails)
    eval_tools = load_jsonl_dicts(args.eval_tools)
    card = json.loads(args.voice_card.read_text(encoding="utf-8"))
    profile_metrics, guidance = load_voice_profile_from_card(card)

    conditions = [
        ("base_zero_shot", None, None),
        ("track1_voice_card", None, guidance),
    ]
    if args.sft_adapter is not None and args.sft_adapter.exists():
        conditions.append(("phase2_sft_lora", args.sft_adapter, None))
    if args.kto_adapter is not None and args.kto_adapter.exists():
        conditions.append(("phase2_sft_kto_lora", args.kto_adapter, None))

    results: List[Dict] = []
    for cond_name, adapter_dir, card_text in conditions:
        res = evaluate_condition(
            cond_name,
            model_path=args.model,
            adapter_path=adapter_dir,
            eval_emails=eval_emails,
            eval_tools=eval_tools,
            profile_metrics=profile_metrics,
            voice_guidance=card_text,
        )
        results.append(res)

    args.out_report.parent.mkdir(parents=True, exist_ok=True)
    args.out_report.write_text(json.dumps({"results": results}, indent=2, sort_keys=True), encoding="utf-8")
    print(json.dumps({"results": results}, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
