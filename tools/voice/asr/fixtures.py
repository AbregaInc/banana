import argparse
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile

import soundfile as sf

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from mix import mix

FLUID = "21da845be254c736aa7f02e68e0b5e129f8deb6f"
PARAKEET = "7dd20fe6b1797d35f5e3307e8b1732d9a178edfe"
NANO = "98f452ae43451bd13c66d9a9ef697f439c5e8a61"
CALL = "https://raw.githubusercontent.com/revdotcom/speech-datasets/c05ab6fd8b4b627d123c922a22a39e993dd37635/earnings21/"
RECORDINGS = {
    "call": ("4330115",
             "b8bcedbb29f9a04aaac25ff8c611b549cca2a0ab7635f76aee26eb0dfe5b9677",
             "6fc925c7781e73830a3810a9107268986f04ad77eae2ce9450404f8b0a99d49c",
             "e5daedde6ae4fdbae85d1550752653a8d889cb07bcac532fabbd28a5d4b9b9ff"),
    "holdout": ("4386541",
                "8ba0f8013f8d3eb7a1aabc390479ebd2c7db895797e79709264b2af71f3c77f2",
                "4ba6c38d75974783e8ece62881b220b26053b5a0e8a22f9e6def48caff06a2e4",
                "f8ebf069c473597bcb21491df338fac829ed9daf1cf65a76ac2e0acc45772bad")
}
PAIRS = (
    "7902-96591-0000", "4198-61336-0003", "5764-299665-0095", "3331-159609-0008",
    "3528-168669-0123", "8131-117029-0003", "3538-163619-0000", "3764-168671-0026",
    "1688-142285-0052", "1998-29455-0018", "6432-63723-0009", "4350-9170-0000",
)


def digest(path):
    with path.open("rb") as stream:
        return sha256_from(stream)


def sha256_from(stream):
    value = sha256()
    for block in iter(lambda: stream.read(1024 * 1024), b""):
        value.update(block)
    return value.hexdigest()


def fetch(url, path, expected):
    if path.is_file() and digest(path) == expected:
        return
    path.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        target = Path(tmp) / "download"
        subprocess.run(["curl", "-fsSL", "--retry", "3", "-o", target, url], check=True)
        if digest(target) != expected:
            raise ValueError(f"Unexpected content for {path.name}")
        target.replace(path)


def librispeech(root):
    path = root / "test-other.tar.gz"
    fetch("https://www.openslr.org/resources/12/test-other.tar.gz", path,
          "d09c181bba5cf717b3dee7d4d592af11a3ee3a09e08ae025c5506f6ebe961c29")
    ids = {f"{first[:-4]}{int(first[-4:])+j:04d}": 250 * i + j
           for i, first in enumerate(PAIRS) for j in range(2)}
    result = {}
    with tempfile.TemporaryDirectory(dir=root) as temp, tarfile.open(path) as archive:
        base = Path(temp)
        for member in archive:
            name = Path(member.name)
            if name.suffix == ".flac" and name.stem in ids:
                audio, rate = sf.read(BytesIO(archive.extractfile(member).read()), dtype="int16")
                sf.write(base / f"{ids[name.stem]}.wav", audio, rate, subtype="PCM_16")
            elif name.name.endswith(".trans.txt"):
                for row in archive.extractfile(member).read().decode().splitlines():
                    key, text = row.split(" ", 1)
                    if key in ids:
                        (base / f"{ids[key]}.txt").write_text(text)
        if len(list(base.glob("*.wav"))) != len(ids):
            raise ValueError("Missing read clips")
        mix(base, base / "mixed")
        for group, source in [("read", base), ("mixed", base / "mixed")]:
            for i in ids.values():
                key = f"{group}-{i:04d}"
                (source / f"{i}.wav").replace(root / "audio" / f"{key}.wav")
                result[key] = (source / f"{i}.txt").read_text()
    return result


def recordings(root):
    refs = {}
    for key, (number, media, text, segments) in RECORDINGS.items():
        for name, checksum in [(f"media/{number}.mp3", media), (f"transcripts/nlp_references/{number}.nlp", text),
                               (f"rttms/{number}.rttm", segments)]:
            fetch(CALL + name, root / Path(name).name, checksum)
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", root / f"{number}.mp3", "-ar", "16000", "-ac", "1",
                        root / "audio" / (key + ".wav")], check=True)
        lines = (root / f"{number}.nlp").read_text().splitlines()[1:]
        refs[key] = " ".join(row.split("|")[0] for row in lines)
    return refs


def render_question(path, text):
    subprocess.run(["say", "-o", path, "--data-format=LEI16@16000", text], check=True)


def questions(root):
    refs = {}
    for index, text in enumerate(json.loads((HERE / "questions.json").read_text())):
        key = f"prompt-{index:02d}"
        render_question(root / "audio" / (key + ".wav"), text)
        refs[key] = text
    return refs


def prepare_fluid(root):
    root.mkdir(exist_ok=True, parents=True)
    if not (root / "FluidAudio").exists():
        with tempfile.TemporaryDirectory(dir=root) as temp:
            subprocess.run(["curl", "-fsSL", "--retry", "3", "-o", Path(temp) / "fluid.tgz",
                            "https://codeload.github.com/FluidInference/FluidAudio/tar.gz/" + FLUID], check=True)
            subprocess.run(["tar", "-xzf", "fluid.tgz"], check=True, cwd=temp)
            (Path(temp) / ("FluidAudio-" + FLUID)).replace(root / "FluidAudio")


def prepare_parakeet(root):
    cache = Path.home() / "Library/Application Support/FluidAudio/Models/parakeet-tdt-0.6b-v3"
    for name, checksum in json.loads((HERE / "parakeet.sha256.json").read_text()).items():
        target = root / "v3" / name
        source = cache / name
        if not target.exists() and source.is_file() and digest(source) == checksum:
            target.parent.mkdir(exist_ok=True, parents=True)
            subprocess.run(["cp", "-c", source, target], check=True)
        fetch(f"https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml/resolve/{PARAKEET}/{name}",
              target, checksum)


def prepare_nano(root):
    for filename, checksum in json.loads((HERE / "nano.sha256.json").read_text()).items():
        fetch(f"https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml/resolve/{NANO}/{filename}",
              root / filename, checksum)


def prepare_models(root):
    prepare_fluid(root)
    prepare_nano(root)
    prepare_parakeet(root)


def prepare(root):
    (root / "audio").mkdir(exist_ok=True, parents=True)
    prepare_models(root)
    refs = {**questions(root), **librispeech(root), **recordings(root)}
    (root / "refs.json").write_text(json.dumps(refs))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("root", type=Path)
    parser.add_argument("--models-only", action="store_true")
    args = parser.parse_args()
    if args.models_only:
        prepare_models(args.root)
    else:
        prepare(args.root)
