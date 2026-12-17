import argparse
from hashlib import sha256
import json
from math import isfinite
from pathlib import Path

from bench import ADAPTERS, MODELS, PAGES, SIZE, fingerprint, score, summary


def expected_rows():
    for name, spec in PAGES.items():
        for variant in range(2):
            for i, (_, expected) in enumerate(spec["tasks"]):
                yield f"{name}-{variant}", i, expected


def validate(report, frames):
    if report["version"] != 1 or report["fixture_sha256"] != fingerprint(frames):
        raise ValueError("Incompatible protocol or fixture")
    adapter = report["adapter"]
    if adapter not in ADAPTERS or tuple(report["model"]) != MODELS[adapter.split("-")[0]]:
        raise ValueError("Unknown checkpoint")
    if report.get("schema") and adapter not in ("holo", "holo4b", "qwen", "mage"):
        raise ValueError("Unknown schema protocol")
    for row, (key, index, target) in zip(report["rows"], expected_rows(), strict=True):
        if (row["frame"], row["index"], row["expected"]) != (key, index, target):
            raise ValueError("Different question or target")
        kind, point = row["kind"], row["point"]
        if kind not in ("abstain", "invalid", "point", "reference") or (point is None) != (kind in ("abstain", "invalid")):
            raise ValueError("Inconsistent proposal")
        if point is not None:
            output = "reference" if adapter in ("qwen-tree", "qwen-query") else "point"
            if (kind != output or type(point) is not list or len(point) != 2
                    or not all(type(v) in (float, int) and isfinite(v) and 0 <= v < size
                               for v, size in zip(point, SIZE))):
                raise ValueError("Invalid coordinate or proposal kind")
        result = score(frames[key]["controls"], target, point, kind)
        if any(row[k] != value for k, value in result.items()):
            raise ValueError("Outcome disagrees with proposed point")
    if summary(report["rows"]) != report["summary"]:
        raise ValueError("Aggregate disagrees with observations")
    return adapter + ("-schema" if report.get("schema") else "")


def agreement(left, right):
    accepted = []
    for a, b in zip(left, right, strict=True):
        if a["frame"] != b["frame"] or a["index"] != b["index"]:
            raise ValueError("Incompatible observations")
        if a["selected"] is None or a["selected"] != b["selected"] or a["disabled"] or b["disabled"]:
            continue
        accepted.append(a)
    return {"correct": sum(row["passed"] for row in accepted),
            "incorrect": sum(not row["passed"] for row in accepted),
            "withheld": len(left) - len(accepted)}


def stale_points(rows, frames):
    total = missed = 0
    for row in rows:
        if not row["passed"] or row["kind"] != "point":
            continue
        page, variant = row["frame"].rsplit("-", 1)
        moved = frames[f"{page}-{1-int(variant)}"]["controls"]
        result = score(moved, row["expected"], row["point"], row["kind"])
        total += 1
        missed += int(not result["passed"])
    return {"original_hits": total, "miss_after_relayout": missed}


def aggregate(reports, frames):
    runs = {}
    by_name = {}
    platforms = {r["platform"] for r in reports}
    if len(platforms) != 1:
        raise ValueError("One platform and at least one run required")
    for report in reports:
        name = validate(report, frames)
        if name in runs:
            raise ValueError("Duplicate adapter")
        rows = report["rows"]
        failures = [i for i, row in enumerate(rows, 1) if not row["passed"]]
        by_name[name] = rows
        enabled = sum(r["expected"] is None and r["selected"] is not None and not r["disabled"] for r in rows)
        runs[name] = dict(summary=report["summary"], model=report["model"], failed_rows=failures,
                          enabled_on_negative=enabled,
                          load_ms=report["load_ms"], peak_mlx_bytes=report["peak_mlx_bytes"])
    result = dict(version=1, platform=platforms.pop(), fixture_sha256=fingerprint(frames), runs=runs)
    if "dexter" in by_name:
        result["dexter_relayout"] = stale_points(by_name["dexter"], frames)
        if "qwen-tree" in by_name:
            result["dexter_qwen_tree_agreement"] = agreement(by_name["dexter"], by_name["qwen-tree"])
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--frames", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("reports", nargs="+", type=Path)
    args = parser.parse_args()
    frames = json.loads((args.frames / "frames.json").read_bytes())
    for name, frame in frames.items():
        if sha256((args.frames / f"{name}.png").read_bytes()).hexdigest() != frame["image"]:
            parser.error("Changed screenshot")
    result = aggregate([json.loads(p.read_bytes()) for p in args.reports], frames)
    with args.output.open("x") as stream:
        json.dump(result, stream, indent=2, sort_keys=True, allow_nan=False)
        stream.write("\n")
    for name, run in result["runs"].items():
        print(name, run["summary"])


if __name__ == "__main__":
    main()
