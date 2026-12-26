import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import statistics
import subprocess
import tempfile
import time
import uuid
import wave

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = (
    "Move the meeting to Friday.",
    "Cancel the reminder.",
    "Send the draft to me for review before you share it.",
    "Keep the original date but change the room to the east studio.",
    "No, leave the message in drafts.",
    "Add milk, coffee, and bread to my grocery list.",
)
MODES = ("baseline", "ready", "loadOnly")


def fixture(folder, index):
    wav = folder / "speech.wav"
    subprocess.run(["say", "-o", str(wav), "--file-format=WAVE", "--data-format=LEI16@16000", FIXTURES[index]], check=True)
    with wave.open(str(wav)) as stream:
        if stream.getparams()[:3] != (1, 2, 16000):
            raise ValueError("Expected mono 16 kHz PCM")
        data = stream.readframes(stream.getnframes())
    path = folder / f"fixture-{index}.pcm"
    path.write_bytes(data)
    return path, hashlib.sha256(data).hexdigest()


def word_errors(reference, actual):
    expected, observed = [re.findall(r"[a-z0-9]+", t.lower()) for t in (reference, actual)]
    last = list(range(len(observed) + 1))
    for i, a in enumerate(expected, 1):
        next_row = [i]
        for j, b in enumerate(observed, 1):
            next_row.append(min(last[j] + 1, next_row[j-1] + 1, last[j-1] + (a != b)))
        last = next_row
    return last[-1], len(expected)


def schedule(repeats, lead):
    for index in range(len(FIXTURES)):
        order = MODES if index < len(MODES) else MODES[::-1]
        for repeat in range(repeats):
            offset = (index + repeat) % len(order)
            for mode in order[offset:] + order[:offset]:
                yield index, mode, lead


def validate_setup(report, setup):
    if report["setup"] != setup or (setup != "bare" and report["loads"] != 1):
        raise ValueError("Install path did not match the requested setup")
    if setup == "bare":
        return
    if report["ctcCachedBefore"] or report["vadCachedBefore"]:
        raise ValueError("Setup comparison requires uncached companions")
    if setup == "transfer" and not report["parallelEligible"]:
        raise ValueError("Transfer overlap was ineligible on this device")
    if report["warmedDuringDownload"] or report["loadStartMs"] + 2 < report["installationMs"]:
        raise ValueError("Preparation overlapped transfer")
    if max(report["thermalStart"], report["thermalEnd"]) >= 2:
        raise ValueError("Device thermally constrained")


def execute(args, folder):
    app = args.app.resolve()
    bundle = plistlib.loads((app / "Info.plist").read_bytes())["CFBundleIdentifier"]
    if not bundle.endswith(".pi-model-bench") or app.name != "DictationBench.app":
        raise ValueError("Expected the isolated DictationBench app")
    target = ["--device", args.device]
    domain = ["--domain-type", "appDataContainer", "--domain-identifier", bundle]
    manifest = json.loads((ROOT / "Banana/Voice/dictation-model.json").read_text())
    output = args.output
    output.mkdir(parents=True, exist_ok=False)
    (output / "manifest.json").write_text(json.dumps(dict(fixtures=FIXTURES, revision=manifest["revision"],
        binary=hashlib.sha256((app / "DictationBench").read_bytes()).hexdigest(),
        plan=list(schedule(args.repeats, args.lead)), setup=args.setup, model=manifest, source={
            name: hashlib.sha256((ROOT / name).read_bytes()).hexdigest() for name in
            ("Banana/Voice/DictationModel.swift", "Banana/Model/TranscriptionSlot.swift",
             "Banana/Voice/SmoothedVad.swift", "Banana/Voice/ParakeetVocabularyBooster.swift", "Banana/Voice/LiveDictation.swift",
             "tools/voice/cold/project.yml", "tools/voice/cold/run.py", "tools/voice/cold/App.swift", "tools/voice/cold/IsolatedEnvironment.swift")
        }), indent=2))
    def device(*parts, check=True):
        result = subprocess.run(["xcrun", "devicectl", "device", *parts], capture_output=True, timeout=120)
        if check and result.returncode:
            reason = next((word for word in ("locked", "denied", "not found", "unavailable", "in use", "developer mode")
                           if word in (result.stdout + result.stderr).decode(errors="replace").lower()), "command failed")
            raise RuntimeError(" ".join(parts[:2]) + " " + reason)
        return result.returncode == 0

    def run(mode, index=0, lead=0):
        run_id = str(uuid.uuid4())
        device("process", "launch", *target, "--terminate-existing", bundle, "--", "--run-id", run_id,
               "--mode", mode, "--fixture", str(index), "--lead", str(lead), "--setup", args.setup)
        end = time.monotonic() + (900 if mode == "install" else 120)
        dest = folder / (run_id + ".json")
        while time.monotonic() < end:
            time.sleep(3 if mode == "install" else 0.8)
            if dest.exists():
                dest.unlink()
            if not device("copy", "from", *target, "--source", "Documents/cold-result.json",
                          "--destination", str(dest), *domain, check=False):
                continue
            report = json.loads(dest.read_text())
            if report.get("run") != run_id:
                continue
            report["fixture"] = index
            report["observedAt"] = time.time()
            if mode in MODES and report.get("success"):
                report["errors"], report["words"] = word_errors(FIXTURES[index], report["text"])
                report["warmErrors"], _ = word_errors(FIXTURES[index], report["warmText"])
            with (output / "trials.jsonl").open("a") as stream:
                stream.write(json.dumps(report) + "\n")
                stream.flush()
                os.fsync(stream.fileno())
            if not report["success"]:
                raise RuntimeError(f"{mode} failed: {report['failure']} {report['code']}")
            if report["mode"] != mode or report["revision"] != manifest["revision"]:
                raise ValueError("Result identity mismatch")
            if mode in MODES:
                if report["source"] != ("reused" if lead > 0 else "decoded") or report["leadMs"] != lead:
                    raise ValueError("Incorrect speculation path")
                if report["sha256"] != hashes[index] or report["loads"] != 1:
                    raise ValueError("Incorrect input or repeated model load")
                print(index, mode, round(report["stopToTextMs"]), "ms", report["errors"], "word errors", flush=True)
            else:
                print(mode, round(report["elapsedMs"]), "ms", flush=True)
            return report
        raise TimeoutError(mode)

    device("install", "app", *target, str(app))
    hashes = {}
    for index in range(len(FIXTURES)):
        path, hashes[index] = fixture(folder, index)
        device("copy", "to", *target, "--source", str(path), "--destination", "Documents/" + path.name, *domain)
    try:
        install = run("install")
        validate_setup(install, args.setup)
        run("baseline")
        for index, mode, lead in schedule(args.repeats, args.lead):
            run(mode, index, lead)
    finally:
        if not run("cleanup").get("removed"):
            raise RuntimeError("Model removal unverified")
    rows = [json.loads(line) for line in (output / "trials.jsonl").read_text().splitlines()]
    for mode in MODES:
        group = [r for r in rows[2:-1] if r["mode"] == mode]
        if not group:
            continue
        print(mode, len(group), "processes", round(statistics.median(r["stopToTextMs"] for r in group)), "median ms")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("device")
    parser.add_argument("app", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--lead", type=int, default=0, help="Milliseconds of settled speech before simulated stop")
    parser.add_argument("--setup", choices=("bare", "serial", "transfer"), default="bare")
    parser.add_argument("--repeats", type=int, default=1)
    args = parser.parse_args()
    if not 0 <= args.lead <= 15_000 or not 0 <= args.repeats <= 10:
        parser.error("Expected 0–15000 ms lead and 0–10 repeats")
    with tempfile.TemporaryDirectory(dir=ROOT / ".build/test-scratch") as tmp:
        execute(args, Path(tmp))
