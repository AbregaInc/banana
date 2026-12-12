import argparse
from hashlib import sha256
import json
import math
from pathlib import Path
import re

if __package__:
    from . import bench
else:
    import bench


FENCE = re.compile(r"```json[ \t]*\r?\n(.*)\r?\n```", re.IGNORECASE | re.DOTALL)


def rescore(source):
    fixtures = bench.FIXTURES.read_bytes()
    if (not isinstance(source, dict) or source.get("suite") != "meetings"
            or type(source.get("version")) is not int or source["version"] != 1
            or source.get("fixture_sha256") != sha256(fixtures).hexdigest() or source.get("profile") is not None
            or not source.get("model") or not isinstance(source.get("rows"), list)):
        raise ValueError("Expected a strict meeting report for the current fixtures")
    rows = []
    for original, (key, kind, _, expected) in zip(source["rows"], bench.cases(json.loads(fixtures)), strict=True):
        if not isinstance(original, dict):
            raise ValueError(f"Invalid case at {key}")
        ms = original.get("ms")
        if (original.get("id") != key or original.get("kind") != kind or original.get("expected") != expected
                or type(ms) not in (int, float) or not math.isfinite(ms) or ms < 0):
            raise ValueError(f"Missing, reordered or inconsistent case at {key}")
        row = dict(id=key, kind=kind, expected=expected, ms=ms)
        rows.append(row)
        if "raw" not in original:
            row["error"] = original.get("error", "Missing response")
            continue
        raw = row["raw"] = original["raw"]
        if not isinstance(raw, str) or original.get("truncated") or original.get("complete", True) is not True:
            row["error"] = original.get("error", "Incomplete response")
            continue
        block = FENCE.fullmatch(raw.strip(" \t\r\n")) if raw.count("```") == 2 else None
        row["unwrapped"] = block is not None
        try:
            row.update(bench.score(bench.parse(block.group(1) if block else raw), expected))
        except ValueError as error:
            row["error"] = str(error)
    return dict(source, profile="json-fence", rows=rows, summary=bench.summarize(rows))


def main(argv=None):
    parser = argparse.ArgumentParser(description="Rescore strict meeting responses allowing one complete JSON fence")
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("reports", nargs="+", type=Path)
    args = parser.parse_args(argv)
    results = [rescore(json.loads(path.read_bytes(), object_pairs_hook=bench.unique_fields)) for path in args.reports]
    args.output.mkdir(mode=0o700, parents=True)
    for index, result in enumerate(results, 1):
        path = args.output / f"{index:02d}.json"
        with path.open("x") as target:
            json.dump(result, target, indent=2, allow_nan=False)
            target.write("\n")
        count = sum(bool(row.get("unwrapped")) for row in result["rows"])
        print(path, result["model"], result.get("mode", ""), "unwrapped", count, json.dumps(result["summary"]))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError) as error:
        raise SystemExit(str(error))
