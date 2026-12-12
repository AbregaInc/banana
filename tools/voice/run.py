import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
from datetime import datetime, timezone

ROOT = Path(__file__).resolve().parents[2]
HERE = ROOT / "tools/voice"


def jobs(args):
    destination = args.output
    if "asr" in args.suites:
        out = destination / "asr"
        models = ["--models", *args.models] if args.models else []
        yield ["tools/voice/asr/run.sh", args.target, "--profile", *args.profiles, "--output", out, *models]
        cache = Path(os.environ.get("BANANA_VOICE_CACHE", ROOT / ".build/voice-eval"))
        if not args.models or "diarizer" in args.models and len(args.models) > 1:
            for profile in args.profiles:
                if profile in ("call", "holdout"):
                    yield [cache / ".venv/bin/python", "-B", HERE / "asr/playback.py", "--root", cache, "--output", out,
                           "--profile", profile, "--runtime", "mac" if args.target == "mac" else "simulator"]
        if args.moonshine:
            yield ["uv", "run", "--no-project", "--no-build", "--python", "3.11", "--with", "moonshine-voice==0.1.6",
                   "--with", "numpy==2.4.6", "python", "-B", HERE / "asr/moonshine.py", "--root", cache, "--output", out]
            yield [cache / ".venv/bin/python", "-B", HERE / "asr/bench.py", "--root", cache, "--output", out,
                   "--score-only", "--profile", "short", "--models", "moonshine"]
    if "spoken" in args.suites:
        replay = ["--replay", args.spoken_replay.resolve()] if args.spoken_replay else []
        yield ["tools/voice/asr/run.sh", "mac", "--spoken", "--output", destination / "spoken", *replay]
    if "tts" in args.suites:
        yield ["tools/voice/tts/run.sh", "--output", destination / "tts"]
    if "meetings" in args.suites:
        bench = [sys.executable, "-B", HERE / "meetings/bench.py"]
        folder = destination / "meetings"
        yield [*bench, "--output", folder / "apple.json"]
        yield [*bench, "--structured", "--output", folder / "apple-structured.json"]
        yield [*bench, "--citations", "--output", folder / "apple-citations.json"]
        if args.mlx:
            yield [*bench, "--mlx", args.mlx, "--output", folder / "mlx.json"]
    if "duplex" in args.suites:
        yield ["tools/voice/duplex/run.sh", destination / "duplex"]
    for model in ("persona", "sov"):
        if model in args.suites:
            local = HERE / "local"
            options = ["--short"] if model == "sov" else []
            yield ["uv", "run", "--no-project", "--no-build", "--python", "3.12",
                   "--with-requirements", local / "requirements.txt", "python", "-B", local / "local_eval.py",
                   model, *options, "--output", destination / model]


def main():
    parser = argparse.ArgumentParser(description="Run voice evaluations serially on the local Mac or a pooled simulator.")
    parser.add_argument("suites", nargs="+", choices=["asr", "spoken", "tts", "meetings", "duplex", "persona", "sov"])
    parser.add_argument("--target", choices=["mac", "phone", "pad"], default="mac", help="ASR runtime")
    parser.add_argument("--profiles", nargs="+", choices=["smoke", "short", "call", "holdout"], default=["short", "call", "holdout"])
    parser.add_argument("--models", nargs="+", help="Select ASR candidates instead of all bundled adapters")
    parser.add_argument("--moonshine", action="store_true", help="Also run streaming English on the Mac")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--spoken-replay", type=Path, help="Reuse a previous spoken suite audio directory")
    parser.add_argument("--mlx", type=Path, help="Additional local MLX directory for the meeting suite")
    args = parser.parse_args()
    if args.spoken_replay and "spoken" not in args.suites:
        parser.error("--spoken-replay requires the spoken suite")
    if args.moonshine and ("asr" not in args.suites or "short" not in args.profiles or args.target != "mac"):
        parser.error("Moonshine needs the short ASR suite on the Mac")
    if not args.output:
        args.output = ROOT / "private/voice-evidence" / datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    args.output = args.output.resolve()
    if args.mlx:
        args.mlx = args.mlx.resolve()
    args.output.mkdir(exist_ok=False, parents=True)
    print(args.output, flush=True)
    failed = []
    for job in jobs(args):
        result = subprocess.run(job, cwd=ROOT)
        if result.returncode:
            failed.append([Path(job[0]).name, Path(job[-1]).name, result.returncode])
    reports = sorted(args.output.glob("*/*.json"))
    if reports:
        subprocess.run([sys.executable, "-B", HERE / "report.py", *reports,
                        "--snapshot", args.output / "snapshot.json"], check=True)
    if failed or not reports:
        print("Incomplete run", json.dumps(failed), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
