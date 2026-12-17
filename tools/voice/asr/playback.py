import argparse
from itertools import groupby
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np
from rapidfuzz.distance import Indel
from scipy.optimize import linear_sum_assignment

from metrics import call_reference, words, report, RECORDINGS


def checkpoints(anchors, turns):
    groups = [list(group) for _, group in groupby(turns, key=lambda s: s[0])]
    return [(index, group[0][0], min(start + .5, (start + group[-1][2]) / 2))
            for (index, start), group in zip(anchors.items(), groups, strict=True)]


def score(reference, cues, entries, playback):
    expected = np.empty(len(reference), dtype=int)
    for turn, (start, _, _) in enumerate(cues):
        end = cues[turn + 1][0] if turn + 1 < len(cues) else len(reference)
        expected[start:end] = turn
    speakers = {name: i for i, name in enumerate(sorted({s for _, s, _ in cues}))}
    labels = playback["labels"]
    matrix = np.zeros((len(speakers), max((x for x in labels if x is not None), default=-1) + 1), dtype=int)
    hypothesis, source = [], []
    for k, entry in enumerate(entries):
        tokens = words(entry["word"])
        hypothesis.extend(tokens)
        source.extend([k] * len(tokens))
    indexed = set()
    aligned = 0
    for i, j, count in Indel.opcodes(reference, hypothesis).as_matching_blocks():
        for offset in range(count):
            aligned += 1
            idx = source[j + offset]
            turn = int(expected[i + offset])
            indexed.add((turn, idx))
            if labels[idx] is not None:
                matrix[speakers[cues[turn][1]], labels[idx]] += 1
    correct = matrix[linear_sum_assignment(matrix, maximize=True)].sum()
    if len(playback["positions"]) != len(cues) or len(labels) != len(entries):
        raise ValueError("Incomplete playback response")
    rows = [{"id": str(i + 1), "passed": (i, idx) in indexed} for i, idx in enumerate(playback["positions"])]
    summary = dict(total=len(rows), passed=sum(r["passed"] for r in rows), reference_words=len(reference),
                   aligned=aligned, attributed=int(correct), unlabeled=aligned - int(matrix.sum()))
    return summary, rows


def evaluate(root, directory, binary, runtime, model, profile):
    def read(name):
        path = directory / f"{runtime}-{profile}-{name}"
        raw = json.loads(path.with_suffix(".jsonl").read_text())
        saved = json.loads(path.with_suffix(".json").read_text())
        current = report(root, [raw], name, runtime, [profile])
        if current["fixture_sha256"] != saved["fixture_sha256"]:
            raise ValueError("Mismatched audio or references")
        return raw["result"]["words"], saved

    def converted(entries):
        return [dict(text=e["word"], start=e["startTime"], end=e["endTime"]) for e in entries]

    entries, data = read(model)
    speakers, _ = read("diarizer")
    reference, anchors, turns = call_reference(root, profile)
    cues = checkpoints(anchors, turns)
    payload = dict(words=converted(entries), speakers=converted(speakers), checkpoints=[t for _, _, t in cues])
    playback = json.loads(subprocess.check_output([binary], input=json.dumps(payload).encode()))
    summary, rows = score(reference, cues, entries, playback)
    data.update(suite="playback", summary=summary, rows=rows)
    with (directory / f"{runtime}-playback-{profile}-{model}.json").open("x") as file:
        file.write(json.dumps(data, indent=2) + "\n")
    print(model, summary)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--runtime", choices=["mac", "simulator"], default="mac")
    parser.add_argument("--profile", choices=RECORDINGS, default="call")
    args = parser.parse_args()
    prefix = f"{args.runtime}-{args.profile}-"
    files = [path for path in sorted(args.output.glob(prefix + "*.json")) if path.stem != prefix + "diarizer"]
    if not files:
        parser.error("No call transcripts to replay")
    with tempfile.TemporaryDirectory() as temp:
        binary = args.binary or Path(temp) / "playback"
        if not args.binary:
            subprocess.run(["tools/agents/xcode-lock.sh", "xcrun", "swiftc", "-D", "BANANA_MODULE_PODCASTS",
                            "Banana/Model/TranscriptModels.swift", "tools/voice/asr/Playback.swift", "-o", binary],
                           check=True)
        for path in files:
            evaluate(args.root, args.output, binary, args.runtime, path.stem.removeprefix(prefix), args.profile)
