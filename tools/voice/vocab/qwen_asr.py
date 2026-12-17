import argparse
import json
from pathlib import Path
import resource
import sys
import time


def vocab_for_size(corpus, size):
    targets = [item["term"] for item in corpus["targets"]]
    if size <= len(targets):
        return targets
    needed = size - len(targets)
    extras = [item["term"] for item in corpus["distractors"][:needed]]
    return targets + extras


def extract_text(output):
    if hasattr(output, "text"):
        return str(output.text).strip()
    if isinstance(output, dict) and "text" in output:
        return str(output["text"]).strip()
    return str(output).strip()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model-id", default="mlx-community/Qwen3-ASR-0.6B-6bit")
    parser.add_argument("--corpus", type=Path, required=True)
    parser.add_argument("--audio-dir", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--sizes", default="25,100,250")
    parser.add_argument("--error-file", type=Path)
    args = parser.parse_args()

    try:
        from mlx_audio.stt.utils import load_model
    except Exception as exc:
        if args.error_file:
            args.error_file.write_text(f"import failure: {exc}\n")
        print(f"mlx-audio import failure: {exc}", file=sys.stderr)
        sys.exit(2)

    corpus = json.loads(args.corpus.read_text())
    sizes = [int(s.strip()) for s in args.sizes.split(",") if s.strip()]
    clips = corpus["utterances"]

    try:
        t0 = time.monotonic()
        model = load_model(args.model_id)
        load_seconds = time.monotonic() - t0
    except Exception as exc:
        if args.error_file:
            args.error_file.write_text(f"model load failure ({args.model_id}): {exc}\n")
        print(f"Qwen3-ASR model load failure: {exc}", file=sys.stderr)
        sys.exit(3)

    rows = []
    for u in clips:
        wav = args.audio_dir / f"{u['id']}.wav"
        d0 = time.monotonic()
        out = model.generate(str(wav), language="English", verbose=False)
        decode_seconds = time.monotonic() - d0
        peak_bytes = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
        rows.append({
            "model": "qwen3-asr-base",
            "vocabSize": sizes[0] if sizes else len(corpus["targets"]),
            "clip": u["id"],
            "text": extract_text(out),
            "decodeSeconds": decode_seconds,
            "loadSeconds": load_seconds,
            "peakBytes": int(peak_bytes),
            "ctcAppliedCount": 0,
        })

    for size in sizes:
        terms = vocab_for_size(corpus, size)
        for u in clips:
            wav = args.audio_dir / f"{u['id']}.wav"
            d0 = time.monotonic()
            out = model.generate(str(wav), language="English", hotwords=terms, verbose=False)
            decode_seconds = time.monotonic() - d0
            peak_bytes = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
            rows.append({
                "model": "qwen3-asr-context",
                "vocabSize": size,
                "clip": u["id"],
                "text": extract_text(out),
                "decodeSeconds": decode_seconds,
                "loadSeconds": load_seconds,
                "peakBytes": int(peak_bytes),
                "ctcAppliedCount": 0,
            })

    args.output.write_text("".join(json.dumps(r) + "\n" for r in rows))


if __name__ == "__main__":
    main()
