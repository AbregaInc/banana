from hashlib import sha256
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import wave

if __package__:
    from . import transcribe
else:
    import transcribe


class ParakeetTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)
        self.clips = {"a": b"\x01\xFE", "b": b"\x00\x00" * 16}
        self.rows = [dict(model="parakeet", clip=str(i), seconds=0.125, result={"text": f" {name}! "})
                     for i, name in enumerate(self.clips)]
        self.enterContext(patch.object(transcribe, "BINARY", Path(__file__)))
        self.enterContext(patch.object(transcribe, "ASR", self.folder))
        self.enterContext(patch.object(transcribe, "MODEL", self.folder))
        (self.folder / "parakeet.sha256.json").write_text(json.dumps({"weight": sha256(b"ok").hexdigest()}))
        (self.folder / "weight").write_bytes(b"ok")
        self.out = self.folder / "output"
        self.run_command = self.enterContext(patch.object(subprocess, "run", side_effect=self.run_batch))

    def run_batch(self, command, **kwargs):
        self.assertTrue(kwargs["check"])
        self.assertEqual(command[1:3], ["parakeet", transcribe.MODEL])
        for path, pcm in zip(command[4:], self.clips.values(), strict=True):
            with wave.open(str(path)) as stream:
                self.assertEqual(stream.getparams()[:3], (1, 2, 16000))
                self.assertEqual(stream.readframes(stream.getnframes()), pcm)
        command[3].write_text("".join(json.dumps(row) + "\n" for row in self.rows))

    def test_decode_once_and_preserve_trimmed_audio_and_per_clip_timings(self):
        self.assertEqual(transcribe.recognize(self.clips, self.out), {"a": ("a!", 125), "b": ("b!", 125)})
        self.run_command.assert_called_once()
        self.assertEqual(list(self.out.iterdir()), [])

    def test_reject_bad_pcm_before_launch(self):
        for clips in [{}, {"empty": b""}, {"odd": b"\x00"}]:
            with self.assertRaises(ValueError):
                transcribe.recognize(clips, self.out)
        self.run_command.assert_not_called()

    def test_reject_missing_duplicate_extra_or_invalid_results(self):
        a, b = self.rows
        for rows in ([a], [a, a], [a, b, b], [a, dict(b, seconds=float("nan"))], [a, dict(b, model="other")]):
            self.rows = rows
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                transcribe.recognize(self.clips, self.out)
            self.assertEqual(list(self.out.iterdir()), [])

    def test_model_must_match_asr_manifest(self):
        (self.folder / "weight").write_bytes(b"bad")
        with self.assertRaises(ValueError):
            transcribe.recognize(self.clips, self.out)
        self.run_command.assert_not_called()

    def test_build_reuses_fixtures_and_takes_the_shared_build_lock(self):
        import sys
        from types import SimpleNamespace
        from unittest.mock import Mock
        fixtures = SimpleNamespace(prepare_fluid=Mock(), prepare_parakeet=Mock())
        self.run_command.side_effect = None
        with patch.dict(sys.modules, fixtures=fixtures), patch.object(transcribe, "HOME", self.folder), \
                patch.object(transcribe.shutil, "copyfile"):
            transcribe.prepare()
        fixtures.prepare_fluid.assert_called_once_with(self.folder)
        fixtures.prepare_parakeet.assert_not_called()
        self.assertEqual(self.run_command.call_args.args[0][:3],
                         [transcribe.ROOT / "tools/agents/xcode-lock.sh", "swift", "build"])
