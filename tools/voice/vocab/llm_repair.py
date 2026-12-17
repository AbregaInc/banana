import argparse
import json
import os
from pathlib import Path
import re
import resource
import sys
import time


THINK_RE = re.compile(r"<think>.*?</think>", re.DOTALL)
FENCE_RE = re.compile(r"^```(?:json)?\s*|\s*```$", re.DOTALL)


def load_vocab_terms(corpus, size):
    targets = [item["term"] for item in corpus["targets"]]
    if size <= len(targets):
        return targets
    needed = size - len(targets)
    extras = [item["term"] for item in corpus["distractors"][:needed]]
    return targets + extras


def extract_repaired_text(raw_output, fallback_text):
    cleaned = THINK_RE.sub("", raw_output).strip()
    stripped = FENCE_RE.sub("", cleaned).strip()
    for candidate in [stripped]:
        try:
            obj = json.loads(candidate)
            if isinstance(obj, dict) and isinstance(obj.get("text"), str) and obj["text"].strip():
                return obj["text"].strip()
        except Exception:
            pass
    match = re.search(r"\{.*\}", stripped, re.DOTALL)
    if match:
        try:
            obj = json.loads(match.group(0))
            if isinstance(obj, dict) and isinstance(obj.get("text"), str) and obj["text"].strip():
                return obj["text"].strip()
        except Exception:
            pass
    return fallback_text


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model-dir", type=Path, required=True)
    parser.add_argument("--corpus", type=Path, required=True)
    parser.add_argument("--input", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--sizes", default="25,100,250")
    args = parser.parse_args()

    os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1")
    from mlx_lm import generate, load
    from mlx_lm.sample_utils import make_sampler

    t0 = time.monotonic()
    model, tokenizer = load(str(args.model_dir))
    load_seconds = time.monotonic() - t0

    corpus = json.loads(args.corpus.read_text())
    sizes = [int(s.strip()) for s in args.sizes.split(",") if s.strip()]
    base_rows = [
        row for row in (json.loads(line) for line in args.input.read_text().splitlines() if line.strip())
        if row.get("model") == "cohere-nano-base"
    ]
    sampler = make_sampler(temp=0.0)

    instructions = (
        "Fix ONLY clear phonetic or capitalization errors for terms listed in Custom Vocabulary. "
        "Do NOT alter ordinary English words, numbers, punctuation, or negations. "
        "If nothing matches, return the transcript unchanged. "
        "Respond with ONLY JSON matching {\"text\": \"...\"}."
    )

    out_rows = []
    for size in sizes:
        terms = load_vocab_terms(corpus, size)
        vocab_block = ", ".join(terms)
        for row in base_rows:
            raw_text = row["text"]
            msgs = [
                {"role": "system", "content": instructions},
                {"role": "user", "content": f"Custom Vocabulary: {vocab_block}\nTranscript: {raw_text}"},
            ]
            prompt = tokenizer.apply_chat_template(
                msgs,
                add_generation_prompt=True,
                enable_thinking=False,
            )
            r0 = time.monotonic()
            generated = generate(model, tokenizer, prompt=prompt, max_tokens=256, sampler=sampler, verbose=False)
            repair_seconds = time.monotonic() - r0
            repaired = extract_repaired_text(generated, raw_text)
            peak_bytes = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
            out_rows.append({
                "model": "cohere-nano-qwen-repair",
                "vocabSize": size,
                "clip": row["clip"],
                "text": repaired,
                "asrSeconds": row.get("decodeSeconds", 0.0),
                "repairSeconds": repair_seconds,
                "decodeSeconds": row.get("decodeSeconds", 0.0) + repair_seconds,
                "loadSeconds": row.get("loadSeconds", 0.0) + load_seconds,
                "peakBytes": max(int(row.get("peakBytes", 0)), int(peak_bytes)),
                "ctcAppliedCount": 0,
            })

    args.output.write_text("".join(json.dumps(r) + "\n" for r in out_rows))


if __name__ == "__main__":
    main()
