import argparse
from collections import defaultdict
from math import ceil
from pathlib import Path
import re


def words(text):
    return re.sub(r"[^\w]+", " ", text.lower().replace("’", "").replace("'", "")).split()


def distance(reference, hypothesis):
    previous = list(range(len(hypothesis) + 1))
    for index, expected in enumerate(reference):
        row = [index + 1]
        for column, heard in enumerate(hypothesis):
            row.append(min(previous[column + 1] + 1, row[column] + 1, previous[column] + (heard != expected)))
        previous = row
    return previous[-1]


def score(folder, log):
    samples = defaultdict(dict)
    references = {path.stem: words(path.read_text()) for path in folder.glob("*.txt")}
    if not references or not all(references.values()):
        raise ValueError("Provide nonempty reference text for each clip")
    for line in log.read_text().splitlines():
        match = re.search(r"VOICE (\S+) (\S+) (\S+) seconds \|(.*)", line)
        if not match:
            continue
        clip, model, seconds, transcript = match.groups()
        if clip in samples[model]:
            raise ValueError(f"Duplicate {model} observation for {clip}")
        samples[model][clip] = (distance(references[clip], words(transcript)), float(seconds) * 1000)
    total = sum(map(len, references.values()))
    for model in {"clean", "verbatim", "v3"} | samples.keys():
        if samples[model].keys() != references.keys():
            raise ValueError(f"Incomplete {model} run")
    for model, results in samples.items():
        errors = sum(item[0] for item in results.values())
        times = [item[1] for item in results.values()]
        percentiles = [round(sorted(times)[ceil(len(times) * q) - 1]) for q in (0.5, 0.95, 0.99, 1)]
        print(model, len(results), "clips,", errors, "/", total, f"({errors/total:.2%})",
              "decode ms p50/p95/p99/max", percentiles)
        print("ms in order", [round(ms) for ms in times])


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("clips", type=Path)
    parser.add_argument("log", type=Path)
    args = parser.parse_args()
    score(args.clips, args.log)
