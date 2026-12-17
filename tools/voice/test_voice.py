from contextlib import redirect_stdout
import io
from pathlib import Path
import tempfile
import unittest
import wave

import numpy as np

from mix import mix, read
from score import distance, score, words


class RecognitionTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.root = Path(self.folder.name)

    def test_word_edits_ignore_case_but_keep_negation(self):
        reference = words("Don’t cancel at 7:30.")
        self.assertEqual(reference, words("DON'T cancel at 7 30"))
        self.assertEqual(distance(reference, words("Cancel at 7:30!")), 1)
        self.assertEqual(distance(reference, words("Do cancel at 8:30")), 2)
        self.assertEqual(distance(reference, []), 5)

    def test_incomplete_and_duplicated_observations_cannot_pass(self):
        (self.root / "clip.txt").write_text("Hello!")
        log = self.root / "run.log"
        lines = [f"VOICE clip {model} 0.002 seconds |Hello.\n" for model in ("clean", "verbatim", "v3")]
        for value in (lines[:-1], lines + lines):
            log.write_text("".join(value))
            with self.assertRaises(ValueError):
                score(self.root, log)
        log.write_text("".join(lines))
        output = io.StringIO()
        with redirect_stdout(output):
            score(self.root, log)
        self.assertEqual(output.getvalue().count("0 / 1 (0.00%)"), 3)

    def test_speech_mix_preserves_clip_lengths_references_and_peak(self):
        for index in range(10):
            with wave.open(str(self.root / f"{index}.wav"), "wb") as output:
                output.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
                output.writeframes(np.arange(20 + index, dtype="<i2").tobytes())
            (self.root / f"{index}.txt").write_text(str(index))
        destination = self.root / "mixed"
        mix(self.root, destination)
        for index in range(10):
            pcm = read(destination / f"{index}.wav")
            self.assertEqual(len(pcm), 20 + index)
            self.assertEqual(max(abs(pcm)), 30000)
            self.assertEqual((destination / f"{index}.txt").read_text(), str(index))
