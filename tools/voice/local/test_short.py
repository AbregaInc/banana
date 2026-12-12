from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import platform
import tempfile
import unittest
from unittest.mock import Mock, patch
import wave

if __package__:
    from . import short
else:
    import short


class ShortTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.out = self.root / "results"
        self.refs = {"prompt-00": "Which room", "read-0000": "The budget", "mixed-0000": "The budget"}
        self.audio = self.root / "audio"
        self.audio.mkdir()
        self.enterContext(redirect_stdout(io.StringIO()))

    def clip(self, name, samples, rate=16000):
        with wave.open(str(self.audio / f"{name}.wav"), "wb") as audio:
            audio.setparams((1, 2, rate, 0, "NONE", ""))
            audio.writeframes(samples)

    def test_prepare_only_short_clips_and_discard_new_archive(self):
        archive = self.root / "test-other.tar.gz"

        def read_pairs(root):
            archive.touch()
            return {"read-0000": "The budget", "mixed-0000": "The budget"}

        with patch.object(short.fixtures, "questions", return_value={"prompt-00": "Which room"}), \
                patch.object(short.fixtures, "librispeech", side_effect=read_pairs) as texts:
            short.prepare(self.root)
            short.prepare(self.root)
            texts.assert_called_once_with(self.root)
        self.assertEqual(json.loads((self.root / "refs.json").read_text()), self.refs)
        self.assertFalse(archive.exists())

    def test_existing_archive_survives_failed_preparation(self):
        archive = self.root / "test-other.tar.gz"
        archive.touch()
        with patch.object(short.fixtures, "questions", return_value={}), \
                patch.object(short.fixtures, "librispeech", side_effect=ValueError):
            with self.assertRaises(ValueError):
                short.prepare(self.root)
        self.assertTrue(archive.exists())
        self.assertFalse((self.root / "refs.json").exists())

    def test_standard_scoring_skips_long_recordings_preserves_caps_and_raw_audio_order(self):
        (self.root / "refs.json").write_text(json.dumps(dict(self.refs, call="", holdout="")))
        samples = [bytes([i, 1]) * 160 for i in range(3)]
        for name, pcm in zip(self.refs, samples):
            self.clip(name, pcm)
        generate = Mock(side_effect=[("Which room?", True), ("The budget.", True), ("The", False)])
        result = short.evaluate(generate, self.root, self.out, "test/model", .25)
        self.assertEqual([call.args for call in generate.call_args_list], [(short.PROMPT, x, 192) for x in samples])
        self.assertEqual((result["platform"], result["profile"], result["host"]), ("mac", "short", platform.platform()))
        self.assertEqual((result["fluid"], result["nano"]), (None, None))
        scores = result["summary"]
        self.assertEqual((scores["load_ms"], scores["total"], scores["passed"], scores["capped"]), (250, 3, 2, 1))
        self.assertGreater(scores["peak_bytes"], 0)
        self.assertEqual(scores["mixed_wer"], 0.5)
        raw = self.out / "short.jsonl"
        self.assertEqual(list(self.out.iterdir()), [raw])
        self.assertEqual([json.loads(line)["clip"] for line in raw.read_text().splitlines()], list(self.refs))
        with self.assertRaises(FileExistsError):
            short.evaluate(generate, self.root, self.out, "test/model", .25)

    def test_invalid_audio_and_failed_generation_leave_partial_evidence(self):
        (self.root / "refs.json").write_text(json.dumps(self.refs))
        for name in self.refs:
            self.clip(name, b"\x00\x01" * 160)
        generate = Mock(side_effect=[("Which room", True), (None, False)])
        with self.assertRaises(ValueError):
            short.evaluate(generate, self.root, self.out, "demo", 0)
        self.assertEqual(json.loads((self.out / "short.jsonl").read_text())["clip"], "prompt-00")
        for rate, payload in ((8000, b"\x00\x01"), (16000, b"")):
            self.clip("bad", payload, rate)
            with self.assertRaises(ValueError):
                short.pcm(self.audio / "bad.wav")
