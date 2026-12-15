import argparse
from collections import defaultdict
import json
from math import ceil
from pathlib import Path
import re
import subprocess
import sys


def words(text):
    return re.sub(r"[^\w]+", " ", text.lower().replace("’", "'").replace("'", "")).split()


def edit_distance(reference, hypothesis):
    previous = list(range(len(hypothesis) + 1))
    for i, expected in enumerate(reference):
        row = [i + 1]
        for j, heard in enumerate(hypothesis):
            row.append(min(previous[j + 1] + 1, row[j] + 1, previous[j] + (heard != expected)))
        previous = row
    return previous[-1]


def contains_lexical_term(hyp_words, term):
    term_words = words(term)
    if not term_words or len(hyp_words) < len(term_words):
        return False
    width = len(term_words)
    for idx in range(len(hyp_words) - width + 1):
        if hyp_words[idx:idx + width] == term_words:
            return True
    return False


def contains_canonical_term(hyp_text, term):
    pattern = r"(?<![A-Za-z0-9])" + re.escape(term) + r"(?![A-Za-z0-9])"
    return re.search(pattern, hyp_text) is not None


def vocab_for_size(corpus, size):
    targets = [item["term"] for item in corpus["targets"]]
    if size <= len(targets):
        return targets
    needed = size - len(targets)
    extras = [item["term"] for item in corpus["distractors"][:needed]]
    return targets + extras


def percentile(values, q):
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, max(0, ceil(len(ordered) * q) - 1))
    return ordered[idx]


def find_false_positives(hyp_text, base_text, ref_text, vocab_terms):
    hyp_w = words(hyp_text)
    base_w = words(base_text)
    ref_w = words(ref_text)
    injected = []
    casing_drifts = []
    for term in vocab_terms:
        in_ref_lex = contains_lexical_term(ref_w, term)
        in_hyp_lex = contains_lexical_term(hyp_w, term)
        in_base_lex = contains_lexical_term(base_w, term)
        if in_hyp_lex and not in_ref_lex and not in_base_lex:
            injected.append(term)
        elif in_ref_lex and contains_canonical_term(hyp_text, term) and not contains_canonical_term(ref_text, term) and not contains_canonical_term(base_text, term):
            casing_drifts.append(term)
    return injected, casing_drifts


def score_observations(corpus, rows, base_lookup):
    target_categories = {item["term"]: item["category"] for item in corpus["targets"]}
    utterances = {u["id"]: u for u in corpus["utterances"]}
    grouped = defaultdict(list)
    for row in rows:
        grouped[(row["model"], int(row["vocabSize"]))].append(row)

    results = []
    for (model, vocab_size), group in sorted(grouped.items(), key=lambda kv: (kv[0][1], kv[0][0])):
        vocab_terms = vocab_for_size(corpus, vocab_size)
        pos_errors = 0
        pos_words = 0
        meet_errors = 0
        meet_words = 0
        dict_errors = 0
        dict_words = 0
        neg_errors = 0
        neg_words = 0
        cat_hits_canonical = defaultdict(int)
        cat_hits_lexical = defaultdict(int)
        cat_total = defaultdict(int)
        fp_events = []
        casing_events = []
        latencies_ms = []
        peak_bytes = 0
        ctc_applied = 0

        for row in group:
            clip_id = row["clip"]
            u = utterances[clip_id]
            ref_text = u["text"]
            hyp_text = row["text"]
            ref_w = words(ref_text)
            hyp_w = words(hyp_text)
            dist = edit_distance(ref_w, hyp_w)
            latencies_ms.append(float(row["decodeSeconds"]) * 1000.0)
            peak_bytes = max(peak_bytes, int(row.get("peakBytes", 0)))
            ctc_applied += int(row.get("ctcAppliedCount", 0))

            if u["positive"]:
                pos_errors += dist
                pos_words += len(ref_w)
                if u["kind"] == "meeting":
                    meet_errors += dist
                    meet_words += len(ref_w)
                else:
                    dict_errors += dist
                    dict_words += len(ref_w)
                for term in u["expected_terms"]:
                    cat = target_categories[term]
                    cat_total[cat] += 1
                    if contains_lexical_term(hyp_w, term):
                        cat_hits_lexical[cat] += 1
                    if contains_canonical_term(hyp_text, term):
                        cat_hits_canonical[cat] += 1
            else:
                neg_errors += dist
                neg_words += len(ref_w)
                base_text = base_lookup.get((model, clip_id), hyp_text)
                injected, drifts = find_false_positives(hyp_text, base_text, ref_text, vocab_terms)
                for term in injected:
                    fp_events.append({"clip": clip_id, "term": term, "base": base_text, "hyp": hyp_text})
                for term in drifts:
                    casing_events.append({"clip": clip_id, "term": term, "hyp": hyp_text})

        total_targets = sum(cat_total.values())
        total_canonical = sum(cat_hits_canonical.values())
        total_lexical = sum(cat_hits_lexical.values())

        category_recall = {}
        for cat in ["person", "organization", "acronym", "technical", "domainWord", "phrase"]:
            denom = cat_total.get(cat, 0)
            category_recall[cat] = {
                "canonical": round(cat_hits_canonical.get(cat, 0) / denom, 4) if denom else 0.0,
                "lexical": round(cat_hits_lexical.get(cat, 0) / denom, 4) if denom else 0.0,
                "count": denom,
            }

        results.append({
            "model": model,
            "vocabSize": vocab_size,
            "clips": len(group),
            "posWer": round(pos_errors / pos_words, 4) if pos_words else 0.0,
            "meetWer": round(meet_errors / meet_words, 4) if meet_words else 0.0,
            "dictWer": round(dict_errors / dict_words, 4) if dict_words else 0.0,
            "negWer": round(neg_errors / neg_words, 4) if neg_words else 0.0,
            "canonicalRecall": round(total_canonical / total_targets, 4) if total_targets else 0.0,
            "lexicalRecall": round(total_lexical / total_targets, 4) if total_targets else 0.0,
            "targetHitsCanonical": total_canonical,
            "targetHitsLexical": total_lexical,
            "targetTotal": total_targets,
            "categoryRecall": category_recall,
            "falsePositiveCount": len(fp_events),
            "falsePositives": fp_events,
            "casingDriftCount": len(casing_events),
            "p50DecodeMs": round(percentile(latencies_ms, 0.5), 1),
            "p95DecodeMs": round(percentile(latencies_ms, 0.95), 1),
            "peakRssMb": round(peak_bytes / (1024 * 1024), 1),
            "ctcAppliedCount": ctc_applied,
        })
    return results


def render_markdown(summaries):
    lines = [
        "| Model | V | Pos WER | Meet WER | Dict WER | Entity Recall (Canon / Lex) | Neg WER | FP | p50 ms | p95 ms | Peak RSS MB |",
        "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for s in summaries:
        canon_pct = f"{s['canonicalRecall']:.1%}"
        lex_pct = f"{s['lexicalRecall']:.1%}"
        lines.append(
            f"| {s['model']} | {s['vocabSize']} | {s['posWer']:.2%} | {s['meetWer']:.2%} | {s['dictWer']:.2%} | "
            f"{canon_pct} / {lex_pct} | {s['negWer']:.2%} | {s['falsePositiveCount']} | "
            f"{s['p50DecodeMs']:.0f} | {s['p95DecodeMs']:.0f} | {s['peakRssMb']:.1f} |"
        )
    lines.append("")
    lines.append("| Model | V | Person | Organization | Acronym | Technical | Domain | Phrase |")
    lines.append("|---|---:|---:|---:|---:|---:|---:|---:|")
    for s in summaries:
        c = s["categoryRecall"]
        cols = [
            f"{c[cat]['canonical']:.0%}"
            for cat in ["person", "organization", "acronym", "technical", "domainWord", "phrase"]
        ]
        lines.append(f"| {s['model']} | {s['vocabSize']} | " + " | ".join(cols) + " |")
    fps = [(s["model"], s["vocabSize"], fp) for s in summaries for fp in s["falsePositives"]]
    if fps:
        lines.append("")
        lines.append("False positives:")
        for model, v, fp in fps:
            lines.append(f"- `{model}` (V={v}, {fp['clip']}): injected `{fp['term']}` (`{fp['base']}` -> `{fp['hyp']}`)")
    return "\n".join(lines) + "\n"


def render_wavs(corpus, audio_dir):
    audio_dir.mkdir(parents=True, exist_ok=True)
    paths = []
    for u in corpus["utterances"]:
        wav = audio_dir / f"{u['id']}.wav"
        if not wav.exists():
            subprocess.run(["say", "-o", str(wav), "--data-format=LEI16@16000", u["text"]], check=True)
        paths.append(wav)
    return paths


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--corpus", type=Path, required=True)
    parser.add_argument("--audio-dir", type=Path, required=True)
    parser.add_argument("--observations", type=Path, nargs="+", required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    args = parser.parse_args()

    corpus = json.loads(args.corpus.read_text())
    rows = []
    for obs_path in args.observations:
        if obs_path.exists():
            rows.extend(json.loads(line) for line in obs_path.read_text().splitlines() if line.strip())

    raw_base_by_family = {}
    for row in rows:
        m = row["model"]
        if m == "parakeet-base":
            raw_base_by_family[("parakeet", row["clip"])] = row["text"]
        elif m == "cohere-nano-base":
            raw_base_by_family[("cohere", row["clip"])] = row["text"]
        elif m == "qwen3-asr-base":
            raw_base_by_family[("qwen3-asr", row["clip"])] = row["text"]

    base_lookup = {}
    for row in rows:
        m = row["model"]
        clip = row["clip"]
        if m.startswith("parakeet"):
            base_lookup[(m, clip)] = raw_base_by_family.get(("parakeet", clip), row["text"])
        elif m.startswith("cohere-nano"):
            base_lookup[(m, clip)] = raw_base_by_family.get(("cohere", clip), row["text"])
        elif m.startswith("qwen3-asr"):
            base_lookup[(m, clip)] = raw_base_by_family.get(("qwen3-asr", clip), row["text"])

    summaries = score_observations(corpus, rows, base_lookup)
    markdown = render_markdown(summaries)

    args.output_dir.mkdir(parents=True, exist_ok=True)
    (args.output_dir / "report.json").write_text(json.dumps({"summaries": summaries, "observations": rows}, indent=2) + "\n")
    (args.output_dir / "summary.md").write_text(markdown)
    print(markdown)


if __name__ == "__main__":
    main()
