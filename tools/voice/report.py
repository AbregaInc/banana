import argparse
import hashlib
import json
import math
from pathlib import Path
import re
import sys

QUALITY = {
    "asr": ("passed", "capped", "warnings", "within_500ms", "matched", "invalid_timings"),
    "meetings": ("passed", "answer", "speaker", "evidence", "errors", "abstentions"),
    "tts": ("passed", "clipped"),
    "duplex": ("passed", "replies"),
    "turns": ("passed", "replies"),
    "speakers": ("der",),
    "playback": ("passed", "attributed", "aligned"),
}
QUALITY["spoken-meetings"] = (*QUALITY["meetings"], "word_errors")
HIGHER = {"aligned", "attributed", "passed", "answer", "speaker", "evidence", "abstentions", "replies", "within_500ms", "matched"}


def snapshot(data):
    suite = data["suite"]
    summary = data["summary"]
    if suite not in QUALITY or not re.fullmatch("[a-f0-9]{64}", data["fixture_sha256"]):
        raise ValueError("Unknown suite or invalid fixture checksum")
    if suite == "spoken-meetings":
        audio = data["audio"]
        if set(audio) != {r["id"] for r in data["rows"]} or any(
                not re.fullmatch("[a-f0-9]{64}", digest) for digest in audio.values()):
            raise ValueError("Incomplete spoken fixture")
        fingerprint = hashlib.sha256(json.dumps(audio, sort_keys=True).encode()).hexdigest()
        data = dict(data, profile=fingerprint, mode=f"{data['input']} {data['mode']}")
        summary = {k: v for k, v in summary.items() if k not in ("gained", "lost")}
        data["summary"] = summary
    total = summary["total"]
    if not isinstance(total, int) or total <= 0 or not data["model"] or data["version"] != 1:
        raise ValueError("Empty or unsupported result")
    for key, value in summary.items():
        if value is None and key in {"p50_seek_ms", "p95_seek_ms"} and summary.get("matched") == 0:
            continue
        if type(value) not in (float, int) or not math.isfinite(value):
            raise ValueError(f"Invalid measurement for {key}")
    if suite != "speakers" and not 0 <= summary["passed"] <= total:
        raise ValueError("Invalid pass count")
    metadata = ("suite", "model", "version", "fixture_sha256", "mode", "profile", "host", "platform",
                "macos", "arch", "fluid", "parakeet", "nano", "judge", "peak_mlx_bytes", "summary")
    entry = {k: data[k] for k in metadata if k in data}
    keys = []
    for row in data["rows"]:
        key = row["clip"] if suite in ("asr", "speakers") else row["id"]
        keys.append((key, row.get("trial")))
    if len(set(keys)) != total or len(keys) != total:
        raise ValueError("Missing or duplicate observations")
    if suite != "speakers":
        outcomes = []
        for row in data["rows"]:
            if suite == "asr":
                outcomes.append(row["errors"] == 0)
            elif suite in ("meetings", "spoken-meetings") and "error" in row:
                outcomes.append(False)
            else:
                outcomes.append(row["passed"])
        if not all(type(v) is bool for v in outcomes) or sum(outcomes) != summary["passed"]:
            raise ValueError("Pass count disagrees with rows")
        entry["failed_rows"] = [i for i, ok in enumerate(outcomes, 1) if not ok]
    entry["cases_sha256"] = hashlib.sha256(json.dumps(keys).encode()).hexdigest()
    return entry


def label(run):
    return " ".join(str(run[k]) for k in ("suite", "platform", "profile", "model", "mode") if k in run)


def compare(old, new):
    before, after = old["summary"], new["summary"]
    for key in ("suite", "version", "fixture_sha256", "cases_sha256", "judge", "platform", "profile", "macos", "arch", "host"):
        if old.get(key) != new.get(key):
            raise ValueError(f"Incompatible {key}")
    if set(before) != set(after) or before["total"] != after["total"]:
        raise ValueError("Incompatible metric set or sample count")
    regressions = []
    losses = set(new.get("failed_rows", [])) - set(old.get("failed_rows", []))
    if losses:
        print("Newly failing rows", sorted(losses))
        regressions.append("failed_rows")
    for key in sorted(before):
        if before[key] is None or after[key] is None:
            continue
        delta = after[key] - before[key]
        if delta == 0:
            continue
        quality = key in QUALITY[old["suite"]] or key.endswith(("wer", "_seek_ms"))
        regressed = quality and (delta < 0 if key in HIGHER else delta > 0)
        if regressed:
            regressions.append(key)
        print(f"{key:24} {before[key]:12.6g} -> {after[key]:12.6g}  ({delta:+.6g})", "regression" if regressed else "")
    return regressions


def main():
    parser = argparse.ArgumentParser(description="Summarize voice evaluations or compare two compatible runs")
    parser.add_argument("files", type=Path, nargs="+")
    options = parser.add_mutually_exclusive_group()
    options.add_argument("--snapshot", type=Path)
    options.add_argument("--compare", action="store_true")
    options.add_argument("--against", type=Path)
    parser.add_argument("--reference", help="Match one candidate to the specified row in --against")
    args = parser.parse_args()
    if args.reference and (not args.against or len(args.files) != 1):
        parser.error("Use --reference with --against and one report file")
    entries = [snapshot(json.loads(path.read_text())) for path in args.files]
    if args.compare:
        if len(entries) != 2:
            parser.error("Supply a reference and a candidate")
        print(label(entries[0]), "→", label(entries[1]))
        return int(bool(compare(*entries)))
    index = {label(entry): entry for entry in entries}
    if len(index) != len(entries):
        parser.error("Duplicate run, select one observation set per model")
    if args.snapshot:
        with args.snapshot.open("x") as stream:
            json.dump(index, stream, indent=2, sort_keys=True, allow_nan=False)
            stream.write("\n")
    previous = json.loads(args.against.read_text()) if args.against else {}
    if args.reference:
        if args.reference not in previous:
            parser.error("Unknown snapshot entry")
        print(args.reference, "→", label(entries[0]))
        return int(bool(compare(previous[args.reference], entries[0])))
    missing = previous.keys() - index.keys()
    if missing:
        parser.error("Missing runs: " + ", ".join(sorted(missing)))
    failed = False
    for name, entry in sorted(index.items()):
        print(name)
        if name in previous:
            failed |= bool(compare(previous[name], entry))
        else:
            print(json.dumps(entry["summary"], sort_keys=True))
    return int(failed)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, KeyError, OSError) as error:
        sys.exit(str(error))
