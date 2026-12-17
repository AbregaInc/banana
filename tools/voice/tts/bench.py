import argparse
import hashlib
import json
import math
import platform
import subprocess
import sys
import tempfile
from importlib.metadata import version
from pathlib import Path
from time import perf_counter

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from score import distance, words

MODELS = {
    "ggml-base.en.bin": "a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002",
    "phonon/config.json": "b5d0f88353638370d94035b7d73d7d6577c0554d78f8d7ecfd40490aae39ae85",
    "phonon/default-voice.safetensors": "dc537478eaadc1a5257fcda2e3501ab81e14c111a5d95a5838f350db2afd0f1a",
    "phonon/model.q8.gguf": "a7d9aad2cd6dc66473f24a08bc6d2939030ef4d751ef82349361fbef3272dbae",
    "phonon/tokenizer.json": "691a00068fa7b989f2f3e5ae5daa2d1a5bb319f2d5360deafcfb19a8bb6e7936",
}


class Apple:
    def __init__(self, models):
        import AVFoundation as av
        self.av = av
        if not av.AVSpeechSynthesisVoice.currentLanguageCode().startswith("en"):
            raise ValueError("English replies require an English system language")
        self.synth = av.AVSpeechSynthesizer.alloc().init()
        self.details = {"language": av.AVSpeechSynthesisVoice.currentLanguageCode(),
                        "pyobjc": version("pyobjc-framework-AVFoundation")}

    def render(self, text):
        from Foundation import NSRunLoop, NSDate

        chunks = []
        errors = []
        finished = False

        def receive(buffer):
            nonlocal finished
            try:
                length = buffer.frameLength()
                if not length:
                    finished = True
                    return
                if buffer.format().channelCount() != 1 or buffer.floatChannelData() is None:
                    raise ValueError("Expected mono float audio")
                pcm = np.asarray(buffer.floatChannelData()[0][:length], dtype=np.float32)
                chunks.append((perf_counter(), int(buffer.format().sampleRate()), pcm))
            except Exception as error:
                errors.append(error)
                finished = True

        utterance = self.av.AVSpeechUtterance.speechUtteranceWithString_(text)
        self.synth.writeUtterance_toBufferCallback_(utterance, receive)
        deadline = perf_counter() + 30
        loop = NSRunLoop.currentRunLoop()
        while not finished:
            if perf_counter() > deadline:
                raise TimeoutError("Missing end of Apple PCM stream")
            loop.runUntilDate_(NSDate.dateWithTimeIntervalSinceNow_(0.002))
        if errors:
            raise errors[0]
        return chunks


class Phonon:
    def __init__(self, models):
        import ptts
        ptts.set_num_threads(2)
        self.synth = ptts.TTS(str(models / "phonon"), lang="en", quant="q8", device="cpu", rewrites="all")
        self.details = {"runtime": ptts.__version__, "voice": "default", "threads": 2, "rewrites": "all"}

    def render(self, text):
        with self.synth.stream(text, seed=42) as audio:
            return [(perf_counter(), self.synth.sample_rate, chunk) for chunk in audio]


def measure(start, chunks):
    if not chunks:
        raise ValueError("Empty PCM stream")
    rate = chunks[0][1]
    frames = 0
    ready = 0
    previous = start
    for timestamp, hz, pcm in chunks:
        if hz <= 0 or hz != rate or pcm.ndim != 1 or not pcm.size or timestamp < previous:
            raise ValueError("Invalid PCM stream")
        ready = max(ready, timestamp - start - frames / rate)
        frames += pcm.size
        previous = timestamp
    audio = np.concatenate([chunk[2] for chunk in chunks])
    signal = np.flatnonzero(np.abs(audio) >= .01)
    if not np.isfinite(audio).all() or not signal.size:
        raise ValueError("Invalid or silent reply")
    elapsed = previous - start
    return {
        "ms": (chunks[0][0] - start) * 1000,
        "onset_ms": (ready + int(signal[0]) / rate) * 1000,
        "duration_s": frames / rate,
        "rtf": elapsed / (frames / rate),
        "rate_hz": rate,
        "clipped": int((np.abs(audio) >= 1).sum()),
    }, audio


def assess(case, heard):
    references = [case["text"], *case.get("alternatives", [])]
    errors = min(distance(words(text), words(heard)) for text in references)
    return {"heard": heard, "errors": errors, "words": len(words(case["text"])), "passed": errors == 0}


def summarize(rows):
    def percentile(key, q):
        return sorted(row[key] for row in rows)[math.ceil(len(rows) * q) - 1]

    return {
        "total": len(rows),
        "passed": sum(row["passed"] for row in rows),
        "wer": sum(row["errors"] for row in rows) / sum(row["words"] for row in rows),
        "p50_ms": percentile("ms", .50),
        "p95_ms": percentile("ms", .95),
        "p50_onset_ms": percentile("onset_ms", .50),
        "p95_onset_ms": percentile("onset_ms", .95),
        "p50_rtf": percentile("rtf", .50),
        "clipped": sum(row["clipped"] for row in rows),
    }


def validate_file(path, digest):
    with path.open("rb") as source:
        if hashlib.file_digest(source, "sha256").hexdigest() != digest:
            raise ValueError(f"Incorrect weights for {path.name}")


def verify(models, engines, download=False):
    for name, digest in MODELS.items():
        if name.startswith("phonon/") and "phonon" not in engines:
            continue
        path = models / name
        if download and not path.exists():
            repo = ("gradium/phonon-31m-en/resolve/0a1604157a6c659480e779361a61f809451d0d49"
                    if name.startswith("phonon/") else
                    "ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1")
            path.parent.mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(dir=path.parent) as folder:
                temp = Path(folder) / path.name
                subprocess.run(["curl", "-fsSL", "--retry", "2", "--max-time", "300",
                                f"https://huggingface.co/{repo}/{path.name}", "-o", temp], check=True)
                validate_file(temp, digest)
                temp.replace(path)
        else:
            validate_file(path, digest)


def run(models, output, engines, rounds, download):
    from pywhispercpp.model import Model
    from scipy.signal import resample_poly

    if any((output / f"{name}.json").exists() for name in engines):
        raise FileExistsError("Choose a fresh report directory")
    verify(models, engines, download)
    data = (HERE / "replies.json").read_bytes()
    cases = json.loads(data)
    if not cases or len({c["id"] for c in cases}) != len(cases) or not all(words(c["text"]) for c in cases):
        raise ValueError("Expected unique, nonempty replies")
    output.mkdir(exist_ok=True, parents=True)
    judge = Model(str(models / "ggml-base.en.bin"), language="en", n_threads=2,
                  no_context=True, temperature=0., temperature_inc=0., print_progress=False,
                  print_realtime=False, context_params={"use_gpu": False}, redirect_whispercpp_logs_to=None)
    by_id = {case["id"]: case for case in cases}
    for name, create in engines.items():
        start = perf_counter()
        engine = create(models)
        loaded = perf_counter()
        cold, _ = measure(loaded, engine.render("Let me check."))
        rows = []
        for trial in range(rounds):
            for case in cases:
                metrics, audio = measure(perf_counter(), engine.render(case["text"]))
                rows.append({"id": case["id"], "trial": trial + 1, **metrics, "audio": audio})
        for row in rows:
            pcm = resample_poly(row.pop("audio"), 16000, row["rate_hz"])
            heard = " ".join(s.text.strip() for s in judge.transcribe(pcm))
            row.update(assess(by_id[row["id"]], heard))
        report = {
            "suite": "tts", "version": 1, "model": name,
            "fixture_sha256": hashlib.sha256(data).hexdigest(),
            "macos": platform.mac_ver()[0], "arch": platform.machine(),
            "settings": engine.details, "judge": f"whisper-base.en pywhispercpp {version('pywhispercpp')}",
            "summary": {**summarize(rows), "load_ms": (loaded - start) * 1000, "cold_ms": cold["ms"]},
            "rows": rows,
        }
        with (output / f"{name}.json").open("x") as target:
            target.write(json.dumps(report, indent=2, allow_nan=False) + "\n")
        print(name, report["summary"], flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    providers = {"apple": Apple, "phonon": Phonon}
    parser.add_argument("--models", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--model", choices=providers)
    parser.add_argument("--rounds", type=int, default=3)
    parser.add_argument("--download", action="store_true", help="Fetch missing public weights")
    args = parser.parse_args()
    if args.rounds <= 0:
        parser.error("Supply a positive number of rounds")
    selected = {args.model: providers[args.model]} if args.model else providers
    run(args.models, args.output, selected, args.rounds, args.download)
