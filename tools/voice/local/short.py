import json
from pathlib import Path
import platform
import resource
import sys
from time import perf_counter
import wave

VOICE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(VOICE))
sys.path.insert(0, str(VOICE / "asr"))
import fixtures
from asr.bench import inputs
from metrics import report

PROMPT = "Transcribe the speech in English verbatim. Output only the transcript."
LIMIT = 192


def prepare(root):
    references = root / "refs.json"
    if references.exists():
        return
    (root / "audio").mkdir(parents=True, exist_ok=True)
    archive = root / "test-other.tar.gz"
    cached = archive.exists()
    try:
        refs = {**fixtures.questions(root), **fixtures.librispeech(root)}
        references.write_text(json.dumps(refs))
    finally:
        if not cached:
            archive.unlink(missing_ok=True)


def pcm(path):
    with wave.open(str(path), "rb") as audio:
        if (audio.getframerate(), audio.getnchannels(), audio.getsampwidth()) != (16000, 1, 2):
            raise ValueError(f"Expected mono PCM16 at 16 kHz for {path.name}")
        frames = audio.getnframes()
        data = audio.readframes(frames)
        if not frames or len(data) != frames * 2:
            raise ValueError(f"Empty or truncated audio for {path.name}")
        return data


def evaluate(generate, root, output, label, load_seconds):
    clips = inputs(root, label, "short")
    output.mkdir(parents=True, exist_ok=True)
    data = []
    with (output / "short.jsonl").open("x") as raw:
        for index, clip in enumerate(clips, start=1):
            start = perf_counter()
            text, completed = generate(PROMPT, pcm(root / "audio" / f"{clip}.wav"), LIMIT)
            elapsed = perf_counter() - start
            if not isinstance(text, str) or not isinstance(completed, bool):
                raise ValueError(f"Invalid response for {clip}")
            row = dict(clip=clip, model=label, load=load_seconds, seconds=elapsed,
                       peakBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
                       result=dict(text=text, words=[], capped=int(not completed)))
            print(json.dumps(row, allow_nan=False), file=raw, flush=True)
            data.append(row)
            if index % 10 == 0 or index == len(clips):
                print(f"Short ASR {index}/{len(clips)}", flush=True)
    result = report(root, data, label, "mac", clips)
    result.update(host=platform.platform(), profile="short", fluid=None, nano=None)
    return result
