import argparse
from pathlib import Path
import wave

import numpy as np
from scipy.io import wavfile


def read(file):
    rate, samples = wavfile.read(file)
    if rate != 16000 or samples.ndim != 1 or samples.dtype != np.int16:
        raise ValueError("Expected mono, 16 kHz, signed 16-bit WAV")
    return samples.astype(np.float64)


def normalized(samples):
    rms = np.sqrt(np.mean(samples * samples))
    if not rms > 0:
        raise ValueError("Empty or silent audio")
    return samples / rms


def mix(source, destination):
    files = sorted(source.glob("*.wav"), key=lambda path: int(path.stem))
    if len(files) < 10:
        raise ValueError("Supply at least five pairs of clips")
    audio = [normalized(read(file)) for file in files]
    destination.mkdir(exist_ok=False)
    for index, (file, speech) in enumerate(zip(files, audio)):
        background = sum(np.resize(audio[(index + offset) % len(audio)], speech.size) for offset in (2, 4, 6, 8))
        combined = speech + normalized(background) * 10 ** (-8 / 20)
        pcm = np.rint(combined * (30000 / np.max(np.abs(combined)))).astype("<i2")
        with wave.open(str(destination / file.name), "wb") as output:
            output.setparams((1, 2, 16000, len(pcm), "NONE", "not compressed"))
            output.writeframes(pcm.tobytes())
        reference = file.with_suffix(".txt")
        (destination / reference.name).write_text(reference.read_text())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    arguments = parser.parse_args()
    mix(arguments.source, arguments.destination)
