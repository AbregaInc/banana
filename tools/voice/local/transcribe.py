import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import wave


ROOT = Path(__file__).resolve().parents[3]
ASR = ROOT / "tools/voice/asr"
HOME = Path(os.environ.get("BANANA_PARAKEET_HOME", ROOT / ".build/voice-parakeet")).resolve()
MODEL = Path(os.environ.get("BANANA_PARAKEET_MODEL", HOME / "v3")).resolve()
BINARY = HOME / ".build/release/VoiceEval"


def verify_model():
    expected = json.loads((ASR / "parakeet.sha256.json").read_text())
    for name, checksum in expected.items():
        with (MODEL / name).open("rb") as stream:
            if hashlib.file_digest(stream, "sha256").hexdigest() != checksum:
                raise ValueError(f"Parakeet v3 checksum mismatch at {name}")


def prepare():
    sys.path.insert(0, str(ASR))
    from fixtures import prepare_fluid, prepare_parakeet

    if MODEL == HOME / "v3":
        prepare_parakeet(HOME)
    verify_model()
    prepare_fluid(HOME)
    target = HOME / "Sources/VoiceEval"
    target.mkdir(exist_ok=True, parents=True)
    shutil.copyfile(ASR / "Package.swift", HOME / "Package.swift")
    shutil.copyfile(ASR / "main.swift", target / "main.swift")
    subprocess.run([ROOT / "tools/agents/xcode-lock.sh", "swift", "build", "--package-path", HOME,
                    "-c", "release", "-j", "5"], check=True)


def recognize(clips, folder):
    if not clips or any(not isinstance(pcm, bytes) or not pcm or len(pcm) % 2 for pcm in clips.values()):
        raise ValueError("Expected nonempty mono 16 kHz signed PCM16 clips")
    if not BINARY.is_file():
        raise FileNotFoundError("Missing Parakeet benchmark executable")
    verify_model()
    folder.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        inputs = {}
        for i, (key, pcm) in enumerate(clips.items()):
            path = Path(tmp) / f"{i}.wav"
            with wave.open(str(path), "wb") as stream:
                stream.setparams((1, 2, 16000, 0, "NONE", ""))
                stream.writeframes(pcm)
            inputs[path] = key
        output = Path(tmp) / "parakeet.jsonl"
        output.touch()
        subprocess.run([BINARY, "parakeet", MODEL, output, *inputs], check=True, timeout=600)
        rows = [json.loads(line) for line in output.read_text().splitlines()]
    result = {}
    for path, row in zip(inputs, rows, strict=True):
        if row["model"] != "parakeet" or row["clip"] != path.stem:
            raise ValueError("Unexpected Parakeet result sequence")
        text, elapsed = row["result"]["text"], row["seconds"] * 1000
        if not isinstance(text, str) or elapsed < 0 or not math.isfinite(elapsed):
            raise ValueError("Invalid Parakeet result")
        result[inputs[path]] = (text.strip(), elapsed)
    return result
