import argparse
import hashlib
import json
from collections import Counter, defaultdict
from pathlib import Path

HERE = Path(__file__).resolve().parent


def cases():
    fixtures = HERE / "fixtures"
    for key, row in json.loads((fixtures / "drafts.json").read_text()).items():
        for side, decision in (("allow", "save"), ("block", "withhold")):
            request = dict(subject=row["subject"], earlier=row[side], latest=row["latest"], proposed=row["reply"])
            yield "draft", key, side, request, [decision]
    for index, row in enumerate(json.loads((fixtures / "clarifications.json").read_text())):
        for side in ("ambiguous", "clear"):
            entry = row[side]
            yield "action", index, side, dict(user=entry["user"], state=entry["state"]), entry["accept"]


def canonical(value):
    return json.dumps(value, sort_keys=True, allow_nan=False, separators=(",", ":"))


def panel():
    rows = {}
    for task, pair, side, request, expected in cases():
        key = hashlib.sha256(canonical([task, request]).encode()).hexdigest()
        if key in rows:
            raise ValueError("Duplicate input")
        rows[key] = (task, pair, side, request, expected)
    return rows


def inputs():
    return [dict(id=key, task=task, input=request)
            for key, (task, _, _, request, _) in sorted(panel().items())]


def score(predictions):
    reference = panel()
    seen = set()
    counts = Counter()
    pairs = defaultdict(list)
    failures = []
    for row in predictions:
        key = row["id"]
        if key in seen or key not in reference or set(row) != {"id", "output"}:
            raise ValueError("Unexpected or repeated response")
        seen.add(key)
        task, pair, side, _, expected = reference[key]
        passed = canonical(row["output"]) in {canonical(option) for option in expected}
        counts[side] += int(passed)
        pairs[task, pair].append(passed)
        if not passed:
            failures.append(key)
    if seen != reference.keys():
        raise ValueError("Incomplete response set")
    return dict(correct=dict(counts), pairs={task: sum(all(values) for (name, _), values in pairs.items()
                                                      if name == task) for task in ("draft", "action")},
                failures=sorted(failures))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--responses", type=Path)
    args = parser.parse_args()
    print(json.dumps(score(json.loads(args.responses.read_text())) if args.responses else inputs(), indent=2))
