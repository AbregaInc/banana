from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import numpy as np

from .bench import assess, measure, summarize, verify


class TTSBenchmarkTests(unittest.TestCase):
    def test_onset_includes_leading_silence_and_late_chunks(self):
        initial = (10.010, 1000, np.array([0, 0, 0.1, 0.2]))
        late = (10.030, 1000, np.array([0.1, 0, -1.01]))
        result, pcm = measure(10, [initial, late])
        self.assertAlmostEqual(result["ms"], 10)
        self.assertAlmostEqual(result["onset_ms"], 28)
        self.assertAlmostEqual(result["rtf"], 30 / 7)
        self.assertEqual(result["clipped"], 1)
        self.assertEqual(len(pcm), 7)

    def test_invalid_pcm_cannot_count_as_a_fast_success(self):
        head = (1, 16000, np.array([0.1]))
        for chunks in ([], [(1, 16000, np.zeros(5))], [head, (.9, 16000, np.ones(3))],
                       [head, (2, 16000, np.array([np.nan]))], [head, (2, 24000, np.ones(3))]):
            with self.assertRaises(ValueError):
                measure(0, chunks)

    def test_alternate_number_forms_preserve_negation(self):
        case = {"text": "Do not spend $5.", "alternatives": ["Do not spend five dollars."]}
        good = assess(case, "Do not spend five dollars")
        bad = assess(case, "Do spend five dollars")
        self.assertTrue(good["passed"])
        self.assertFalse(bad["passed"])
        self.assertEqual(bad["errors"], 1)
        rows = [dict(row, ms=t, onset_ms=t+5, rtf=.2, clipped=0)
                for t, row in zip([10, 20, 30], [good, bad, bad])]
        result = summarize(rows)
        self.assertEqual(result["total"], 3)
        self.assertEqual(result["passed"], 1)
        self.assertEqual(result["p50_ms"], 20)
        self.assertEqual(result["p95_onset_ms"], 35)
        self.assertEqual(result["wer"], 2 / 12)

    def test_wrong_judge_weights_fail_before_loading(self):
        with TemporaryDirectory() as folder:
            (Path(folder) / "ggml-base.en.bin").write_bytes(b"truncated")
            with self.assertRaises(ValueError):
                verify(Path(folder), ["apple"])

    def test_failed_download_does_not_poison_retries(self):
        def corrupt(args, check):
            Path(args[-1]).write_bytes(b"truncated")

        with TemporaryDirectory() as folder, patch("subprocess.run", side_effect=corrupt):
            with self.assertRaises(ValueError):
                verify(Path(folder), ["apple"], download=True)
            self.assertEqual(list(Path(folder).iterdir()), [])
