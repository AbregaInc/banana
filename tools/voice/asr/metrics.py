import hashlib
from itertools import groupby
import json
from math import ceil, isfinite

import numpy as np
from rapidfuzz.distance import Indel, Levenshtein
from scipy.optimize import linear_sum_assignment
import soundfile as sf

from fixtures import digest, FLUID, NANO, RECORDINGS
from score import words


def quantile(values, p):
    if values:
        return round(sorted(values)[ceil(len(values) * p) - 1], 3)


def call_reference(root, key):
    number = RECORDINGS[key][0]
    turns = []
    for line in (root / f"{number}.rttm").read_text().splitlines():
        parts = line.split()
        start = float(parts[3])
        turns.append((parts[7], start, start + float(parts[4])))
    labels = [next(group) for _, group in groupby(turns, key=lambda t: t[0])]
    tokens = []
    anchors = {}
    rows = (root / f"{number}.nlp").read_text().splitlines()[1:]
    for (speaker, token), (expected, start, _) in zip(groupby(rows, lambda row: row.split("|")[1]), labels, strict=True):
        if speaker != expected:
            raise ValueError("Reference speakers disagree")
        anchors[len(tokens)] = start
        for row in token:
            tokens.extend(words(row.split("|")[0]))
    return tokens, anchors, turns


def densest_interval(entries):
    starts = sorted(round(entry["startTime"] * 1000) for entry in entries if words(entry["word"]))
    left = 0
    maximum = 0
    offset = None
    for right, start in enumerate(starts):
        while starts[left] <= start - 2000:
            left += 1
        if right - left + 1 > maximum:
            maximum = right - left + 1
            offset = starts[left]
    return maximum, offset


def timing(reference, anchors, entries, duration):
    heard, starts = [], []
    invalid = 0
    previous = 0
    for entry in entries:
        start, end = entry["startTime"], entry["endTime"]
        invalid += int(not (previous <= start <= end <= duration + 0.1))
        previous = start
        for w in words(entry["word"]):
            heard.append(w)
            starts.append(start)
    deltas = {}
    for i, j, count in Indel.opcodes(reference, heard).as_matching_blocks():
        for pos in range(i, i + count):
            if pos in anchors:
                deltas[pos] = round((starts[j + pos - i] - anchors[pos]) * 1000)
    errors = list(map(abs, deltas.values()))
    return dict(anchors=len(anchors), matched=len(deltas), within_500ms=sum(v <= 500 for v in errors),
                p50_seek_ms=quantile(errors, .5), p95_seek_ms=quantile(errors, .95),
                invalid_timings=invalid, timed_wer=Levenshtein.distance(reference, heard) / len(reference),
                offsets_ms=[deltas.get(i) for i in anchors])


def diarization(reference, actual, duration):
    def activity(events):
        labels = {label: i for i, label in enumerate(sorted({e[0] for e in events}))}
        frames = np.zeros((len(labels), ceil(duration * 100)), dtype=np.float32)
        for label, start, end in events:
            if not 0 <= start <= end <= duration + 0.1:
                raise ValueError("Invalid segment")
            frames[labels[label], round(start * 100):round(end * 100)] = 1
        return frames
    truth, detected = activity(reference), activity(actual)
    overlap = truth @ detected.T
    matched = overlap[linear_sum_assignment(overlap, maximize=True)].sum()
    frames = np.maximum(truth.sum(axis=0), detected.sum(axis=0)).sum()
    return dict(der=float((frames - matched) / truth.sum()), speakers=len(detected), expected_speakers=len(truth))


def report(root, data, model, platform, clips):
    refs = json.loads((root / "refs.json").read_text())
    if not clips or len(set(clips)) != len(clips) or [row["clip"] for row in data] != clips:
        raise ValueError("Missing, duplicated or reordered observations")
    signature = hashlib.sha256()
    summary = {"total": len(clips), "load_ms": round(data[0]["load"] * 1000),
               "peak_bytes": max(row["peakBytes"] for row in data)}
    rows = []
    for raw in data:
        key, result, elapsed = raw["clip"], raw["result"], raw["seconds"]
        if raw["model"] != model or not isfinite(elapsed) or elapsed <= 0:
            raise ValueError("Invalid observation")
        path = root / "audio" / (key + ".wav")
        duration = sf.info(path).duration
        signature.update(json.dumps([key, refs[key], digest(path)]).encode())
        if key in RECORDINGS:
            number = RECORDINGS[key][0]
            call_tokens, anchors, turns = call_reference(root, key)
            signature.update(digest(root / f"{number}.rttm").encode())
        row = dict(clip=key, ms=round(elapsed * 1000, 3), audio_seconds=duration)
        if model == "diarizer":
            events = [(w["word"], w["startTime"], w["endTime"]) for w in result["words"]]
            summary.update(diarization(turns, events, duration))
            summary["rtf"] = elapsed / duration
        else:
            ref = words(refs[key])
            row.update(errors=Levenshtein.distance(ref, words(result["text"])), count=len(ref),
                       capped=result["capped"], warning=result.get("warning"))
            if key in RECORDINGS:
                if ref != call_tokens:
                    raise ValueError("Call reference mismatch")
                scores = timing(ref, anchors, result["words"], duration)
                row["offsets_ms"] = scores.pop("offsets_ms")
                summary["peak_words_2s"], row["peak_start_ms"] = densest_interval(result["words"])
                summary.update(scores, call_rtf=elapsed / duration, call_seconds=elapsed)
        rows.append(row)
    if model != "diarizer":
        summary["passed"] = sum(row["errors"] == 0 for row in rows)
        summary["capped"] = sum(row["capped"] for row in rows)
        summary["warnings"] = sum(bool(row["warning"]) for row in rows)
        for group in ("prompt", "read", "mixed", *RECORDINGS):
            subset = [row for row in rows if row["clip"].split("-")[0] == group]
            if not subset:
                continue
            summary[group + "_wer"] = sum(r["errors"] for r in subset) / sum(r["count"] for r in subset)
            if group not in RECORDINGS:
                for p in (50, 95):
                    summary[f"{group}_p{p}_ms"] = quantile([r["ms"] for r in subset], p / 100)
    return dict(suite="speakers" if model == "diarizer" else "asr", version=1,
                fixture_sha256=signature.hexdigest(), platform=platform, model=model, fluid=None if model.startswith(("moonshine", "apple")) else FLUID,
                nano=NANO if model.startswith("nano-") else None, summary=summary, rows=rows)
