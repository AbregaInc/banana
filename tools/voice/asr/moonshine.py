import argparse
from importlib.metadata import version
import json
from pathlib import Path
import resource
import sys
from time import perf_counter
import wave

import numpy as np


def transcribe(model, path):
    with wave.open(str(path), "rb") as audio:
        if (audio.getframerate(), audio.getnchannels(), audio.getsampwidth()) != (16000, 1, 2):
            raise ValueError(f"Expected mono PCM16 at 16 kHz for {path.name}")
        remaining = audio.getnframes()
        if remaining == 0:
            raise ValueError(f"Empty clip {path.name}")
        with model.create_stream(update_interval=0.5) as stream:
            stream.start()
            while remaining:
                frames = min(1280, remaining)
                block = audio.readframes(frames)
                if len(block) != frames * 2:
                    raise ValueError(f"Truncated clip {path.name}")
                samples = np.frombuffer(block, dtype="<i2").astype(np.float32) / 32768
                stream.add_audio(samples.tolist(), sample_rate=16000)
                remaining -= frames
            transcript = stream.stop()
            if transcript is None or any(not line.is_complete for line in transcript.lines):
                raise RuntimeError(f"Missing final transcript for {path.name}")
            return " ".join(line.text.strip() for line in transcript.lines).strip()


def evaluate(root, writer, model, load):
    for key in json.loads((root / "refs.json").read_text()):
        if key in ("call", "holdout"):
            continue
        start = perf_counter()
        text = transcribe(model, root / "audio" / f"{key}.wav")
        row = {"clip": key, "model": "moonshine", "load": load, "seconds": perf_counter() - start,
               "peakBytes": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
               "result": {"text": text, "words": [], "capped": 0}}
        print(json.dumps(row, allow_nan=False), file=writer, flush=True)


def main():
    from moonshine_voice import ModelArch, Transcriber, get_model_for_language

    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    if sys.platform != "darwin" or version("moonshine-voice") != "0.1.6":
        parser.error("Use macOS with moonshine-voice==0.1.6 for this run")
    args.output.mkdir(parents=True, exist_ok=True)
    path = args.output / "mac-short-moonshine.jsonl"
    if path.exists():
        parser.error("Choose a fresh output directory")
    folder, arch = get_model_for_language("en", ModelArch.MEDIUM_STREAMING, cache_root=args.root / "moonshine")
    start = perf_counter()
    with Transcriber(folder, arch, options={"ort_providers": "cpu"}) as model:
        load = perf_counter() - start
        with path.open("x") as writer:
            evaluate(args.root, writer, model, load)


if __name__ == "__main__":
    main()
