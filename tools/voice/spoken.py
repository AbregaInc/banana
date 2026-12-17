import argparse
from copy import deepcopy
from hashlib import sha256
import json
from math import isfinite
from pathlib import Path
import platform
import shutil
import subprocess

from meetings import bench
from score import distance, words


MODELS = {"nano-clean": "q8", "parakeet": "v3"}


def questions(meetings):
    for key, kind, request, _ in bench.cases(meetings):
        yield key, kind, json.loads(request["messages"][0]["text"])["question"]


def substitute(meetings, observations, model):
    edited = deepcopy(meetings)
    targets = (question for meeting in edited for question in meeting["questions"])
    stats = {}
    for (key, _, reference), question, row in zip(questions(meetings), targets, observations, strict=True):
        if row["model"] != model or row["clip"] != key:
            raise ValueError("Unexpected recognizer or question order")
        seconds = row["seconds"]
        result = row["result"]
        if type(seconds) not in (float, int) or not isfinite(seconds) or seconds < 0:
            raise ValueError("Invalid decode time")
        text = result["text"]
        if not isinstance(text, str) or not text.strip() or result["capped"]:
            raise ValueError(f"Unusable recognition at {key}")
        question[1] = text
        stats[key] = dict(wer_errors=distance(words(reference), words(text)), words=len(words(reference)),
                          decode_ms=round(seconds * 1000, 2))
    return edited, stats


def compare(rows, baseline, stats):
    lost, gained = [], []
    for row, original in zip(rows, baseline, strict=True):
        if (row["id"], row["expected"]) != (original["id"], original["expected"]):
            raise ValueError("Cases do not match")
        key = row["id"]
        row.update(stats[key])
        if bool(row.get("passed")) != bool(original.get("passed")):
            (gained if row.get("passed") else lost).append(key)
    return dict(lost=lost, gained=gained, word_errors=sum(r["wer_errors"] for r in rows),
                words=sum(r["words"] for r in rows),
                decode_p50_ms=sorted(r["decode_ms"] for r in rows)[(len(rows) - 1) // 2])


def prepare_audio(source, out, previous, render):
    audio = []
    hashes = {}
    fingerprint = sha256(source).hexdigest()
    if previous:
        report = json.loads((previous / "typed.json").read_bytes())
        if (report["suite"], report["version"], report["input"], report["fixture_sha256"]) != (
                "spoken-meetings", 1, "typed", fingerprint):
            raise ValueError("Incompatible spoken fixture")
    for key, _, question in questions(json.loads(source)):
        path = out / f"{key}.wav"
        if previous:
            shutil.copyfile(previous / path.name, path)
        else:
            render(path, question)
        hashes[key] = sha256(path.read_bytes()).hexdigest()
        audio.append(path)
    if previous and hashes != report["audio"]:
        raise ValueError("Changed question audio")
    return audio, hashes


def main():
    from asr.fixtures import render_question, FLUID, NANO, PARAKEET
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--replay", type=Path)
    parser.add_argument("--grounded", action="store_true")
    parser.set_defaults(mlx=None, structured=True, adapter=None)
    args = parser.parse_args()
    if args.grounded:
        args.structured = False
    out = args.output.resolve()
    out.mkdir(parents=True, mode=0o700)
    source = bench.FIXTURES.read_bytes()
    meetings = json.loads(source)
    audio, hashes = prepare_audio(source, out, args.replay, render_question)
    meta = dict(suite="spoken-meetings", version=1, platform=platform.platform(),
                fixture_sha256=sha256(source).hexdigest(), fluid=FLUID, nano=NANO, parakeet=PARAKEET,
                audio=hashes)
    with bench.adapter(args) as (name, mode, generate):
        baseline = None
        failures = 0
        for label in ("typed", *MODELS):
            data = meetings
            if label in MODELS:
                raw = out / f"{label}.jsonl"
                raw.touch(exist_ok=False)
                with (out / f"{label}.log").open("x") as log:
                    subprocess.run([args.binary.resolve(), label, args.root.resolve() / MODELS[label], raw, *audio],
                                   stdout=log, stderr=subprocess.STDOUT, check=True, timeout=600)
                data, stats = substitute(meetings, map(json.loads, raw.read_text().splitlines()), label)
            summary, rows = bench.evaluate(data, generate)
            if baseline is None:
                baseline = rows
            else:
                summary.update(compare(rows, baseline, stats))
            failures += summary["errors"]
            report = dict(meta, model=name, mode=mode, input=label, summary=summary, rows=rows)
            (out / f"{label}.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")
            print(label, summary, flush=True)
    if failures:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
