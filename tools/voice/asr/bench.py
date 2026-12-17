import argparse
import json
from pathlib import Path
import platform
import subprocess
import sys

from fixtures import PARAKEET, RECORDINGS
from metrics import report

MODELS = ["parakeet", "nano-verbatim", "nano-clean", "nano-sliding", "apple-speech", "apple-dictation", "diarizer"]


def inputs(root, model, profile):
    refs = json.loads((root / "refs.json").read_text())
    if profile in RECORDINGS:
        return [profile]
    if model == "diarizer":
        raise ValueError("Speaker tests require a recording profile")
    if profile == "smoke":
        return ["prompt-03", "prompt-04", "read-0000", "mixed-0000"]
    return [key for key in refs if key not in RECORDINGS]


def run(args, model):
    root = args.root.resolve()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    clips = inputs(root, model, args.profile)
    source = root / ("q8" if model.startswith("nano") else "v3" if model == "parakeet" else "assets")
    prefix = ["xcrun", "simctl", "spawn", args.sim] if args.sim else []
    runtime = "simulator" if args.sim else "mac"
    name = f"{runtime}-{args.profile}-{model}"
    target = output / (name + ".json")
    raw = output / (name + ".jsonl")
    if target.exists() or (not args.score_only and raw.exists()):
        raise FileExistsError(f"Use a new output directory for {name}")
    if not args.score_only:
        source.mkdir(exist_ok=True)
        raw.touch(exist_ok=False)
        cmd = [*prefix, args.binary.resolve(), model, source, raw, *(root / "audio" / f"{key}.wav" for key in clips)]
        with (output / (name + ".log")).open("x") as log:
            job = subprocess.run(cmd, stdout=log, stderr=subprocess.STDOUT, timeout=args.timeout)
        if job.returncode:
            raise RuntimeError(f"{model} failed ({job.returncode}), see {name}.log")
    data = [json.loads(row) for row in raw.read_text().splitlines()]
    result = report(root, data, model, runtime, clips)
    result.update(host=platform.platform(), profile=args.profile)
    if model == "parakeet":
        result["parakeet"] = PARAKEET
    with target.open("x") as stream:
        stream.write(json.dumps(result, indent=2, allow_nan=False) + "\n")
    print(name, json.dumps(result["summary"]), flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--sim")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--profile", nargs="+", choices=["smoke", "short", *RECORDINGS], default=["short", *RECORDINGS])
    parser.add_argument("--models", nargs="+", choices=MODELS + ["moonshine"])
    parser.add_argument("--timeout", type=int, default=1800)
    parser.add_argument("--score-only", action="store_true")
    args = parser.parse_args()
    if "moonshine" in (args.models or []) and (not args.score_only or args.profile != ["short"] or args.sim):
        parser.error("Use moonshine.py first, then --score-only --profile short on macOS")
    if not args.score_only and not args.binary:
        parser.error("Supply the local VoiceEval binary")
    if args.models and "diarizer" in args.models and not RECORDINGS.keys() & set(args.profile):
        parser.error("Speaker tests require a recording profile")
    failed = False
    for profile in args.profile:
        options = argparse.Namespace(**vars(args))
        options.profile = profile
        for model in args.models or MODELS:
            if model == "diarizer" and profile not in RECORDINGS:
                continue
            try:
                run(options, model)
            except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as error:
                print(error, file=sys.stderr)
                failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
