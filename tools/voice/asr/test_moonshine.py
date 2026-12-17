from io import StringIO
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock
import wave

from moonshine import evaluate, transcribe


class MoonshineTests(unittest.TestCase):
    def setUp(self):
        scratch = TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        (self.root / "audio").mkdir()
        self.model = MagicMock()
        self.stream = self.model.create_stream.return_value.__enter__.return_value
        self.stream.stop.return_value = SimpleNamespace(lines=[
            SimpleNamespace(text="Left.", is_complete=True), SimpleNamespace(text="Right.", is_complete=True)])

    def write(self, key, frames=1290, rate=16000):
        path = self.root / "audio" / f"{key}.wav"
        with wave.open(str(path), "wb") as f:
            f.setparams((1, 2, rate, 0, "NONE", "not compressed"))
            f.writeframes(b"\x00\x80" * frames)
        return path

    def test_stream_flushes_short_tail_and_returns_final_lines(self):
        self.assertEqual(transcribe(self.model, self.write("prompt")), "Left. Right.")
        self.stream.start.assert_called_once()
        self.stream.stop.assert_called_once()
        calls = self.stream.add_audio.call_args_list
        self.assertEqual([len(call.args[0]) for call in calls], [1280, 10])
        self.assertEqual(calls[0].args[0][0], -1.0)
        self.assertEqual(calls[-1].kwargs, {"sample_rate": 16000})

    def test_bad_audio_and_missing_final_results_fail(self):
        for path in (self.write("bad", rate=8000), self.write("empty", frames=0)):
            with self.assertRaises(ValueError):
                transcribe(self.model, path)
        self.stream.stop.return_value = None
        with self.assertRaises(RuntimeError):
            transcribe(self.model, self.write("prompt"))

    def test_output_preserves_short_profile_order_and_independent_streams(self):
        refs = {"read": "Left.", "call": "", "mixed": "Right.", "holdout": ""}
        (self.root / "refs.json").write_text(json.dumps(refs))
        self.write("read")
        self.write("mixed")
        output = StringIO()
        evaluate(self.root, output, self.model, .2)
        rows = [json.loads(row) for row in output.getvalue().splitlines()]
        self.assertEqual([r["clip"] for r in rows], ["read", "mixed"])
        self.assertEqual(self.model.create_stream.call_count, 2)
        self.assertEqual(rows[0]["result"], {"text": "Left. Right.", "words": [], "capped": 0})
