import io
from contextlib import redirect_stdout
from importlib.util import find_spec
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import Mock, patch

if __package__:
    from . import local_eval as runner
else:
    import local_eval as runner

from report import compare, snapshot


class TurnTest(unittest.TestCase):
    def setUp(self):
        self.folder = Path(self.enterContext(TemporaryDirectory()))
        self.enterContext(redirect_stdout(io.StringIO()))
        self.pcm = b"\xff\x7f" * 20
        self.speech = self.enterContext(patch.object(runner.benchmark, "speech", return_value=self.pcm))
        self.generate = Mock(side_effect=[(case.expect, True) for case in runner.CASES])

    def run_turns(self, speech=False, stt=None):
        report = runner.turns(self.generate, self.folder, speech, stt)
        return dict(report, version=1, model="fixture")

    def test_text_control_has_distinct_protocol(self):
        text = self.run_turns()
        self.speech.assert_not_called()
        self.assertEqual(text["summary"]["passed"], 3)
        self.assertEqual([c.args[1] for c in self.generate.call_args_list], [c.prompt for c in runner.CASES])
        self.generate.side_effect = [("Cedar", False), ("Maple or Cedar", True), ("Thursday, banana", True)]
        speech = self.run_turns(True)
        self.assertEqual(speech["summary"]["passed"], 0)
        self.assertEqual(self.generate.call_args.args[1], self.pcm)
        with self.assertRaises(ValueError):
            compare(snapshot(text), snapshot(speech))

    def test_identical_audio_and_no_reference_leakage_to_cascade(self):
        direct = self.run_turns(True)
        self.generate.side_effect = [("Cedar", True), ("Maple", True), ("", True)]
        stt = Mock(return_value={c.name: ("recognized speech", 200) for c in runner.CASES})
        cascade = self.run_turns(True, stt)
        self.assertEqual(direct["fixture_sha256"], cascade["fixture_sha256"])
        self.assertEqual(self.generate.call_args.args[1], "recognized speech")
        self.assertEqual(cascade["summary"]["replies"], 2)
        self.assertGreaterEqual(cascade["summary"]["p50_ms"], 200)
        self.assertIn("failed_rows", compare(snapshot(direct), snapshot(cascade)))

    def test_no_credit_for_silent_synthesis(self):
        self.speech.side_effect = [self.pcm] * 3 + [bytes(12)] * 3
        self.assertEqual(self.run_turns(True)["summary"]["passed"], 0)

    def test_stops_and_failures(self):
        for stop, ok in ((106, True), (1, True), (50, False), (None, False)):
            seq = [(8, None)] + ([(stop, None)] if stop else [])
            self.assertEqual(runner.reply(seq, [1, 106, 50], str), ("[8]", ok))
        report = runner.meetings(lambda *_: ("{}", False))
        self.assertEqual(report["summary"]["errors"], report["summary"]["total"])

    @unittest.skipUnless(find_spec("mlx"), "Requires MLX")
    def test_audio_replaces_only_contiguous_placeholder_span_after_gemma_scaling(self):
        import mlx.core as mx
        model = Mock()
        text = model.language_model.model
        text.embed_scale = 2
        text.embed_tokens.return_value = mx.ones((4, 2))
        audio = mx.array([[4., 2.], [0., 6.]])
        token = runner.sov.AUDIO_TOKEN
        actual = runner.splice(model, [3, token, token, 7], audio)
        self.assertEqual((actual * 2).tolist(), [[2, 2], [4, 2], [0, 6], [2, 2]])
        for ids in ([token], [token, 3, token], [3, 7]):
            with self.assertRaises(ValueError):
                runner.splice(model, ids, audio)
