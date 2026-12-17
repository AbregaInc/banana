from contextlib import redirect_stdout
from copy import deepcopy
import io
import unittest

from report import compare, snapshot


class SnapshotTests(unittest.TestCase):
    def setUp(self):
        self.data = dict(suite="meetings", version=1, model="test", fixture_sha256="b" * 64,
                         summary=dict(passed=1, total=2, p95_ms=10),
                         rows=[dict(id="one", passed=True, raw="private"), dict(id="two", passed=False)])

    def test_snapshot_excludes_replies_and_rejects_missing_duplicate_or_invalid_results(self):
        self.assertNotIn("private", str(snapshot(self.data)))
        self.assertEqual(snapshot(dict(self.data, peak_mlx_bytes=32768))["peak_mlx_bytes"], 32768)
        for rows in ([], self.data["rows"][:1], [self.data["rows"][0]] * 2):
            with self.assertRaises(ValueError):
                snapshot(dict(self.data, rows=rows))
        for value in (float("inf"), float("nan")):
            with self.assertRaises(ValueError):
                snapshot(dict(self.data, summary=dict(self.data["summary"], p95_ms=value)))

    def test_compatible_case_sets_and_protocols_required(self):
        old = snapshot(self.data)
        for key, change in (("fixture_sha256", "a" * 64), ("cases_sha256", "a" * 64), ("judge", "new"),
                            ("platform", "other"), ("profile", "smoke"), ("version", 2)):
            with self.assertRaises(ValueError):
                compare(old, dict(old, **{key: change}))

    def test_quality_regressions_fail_even_when_speed_improves(self):
        old = snapshot(self.data)
        new = deepcopy(old)
        with redirect_stdout(io.StringIO()):
            new["summary"]["p95_ms"] = 20
            self.assertFalse(compare(old, new))
            new["summary"].update(passed=0, p95_ms=1)
            self.assertEqual(compare(old, new), ["passed"])

    def test_seek_offsets_are_accuracy_metrics(self):
        old = snapshot(self.data)
        old["summary"]["p95_seek_ms"] = 100
        new = deepcopy(old)
        new["summary"]["p95_seek_ms"] = 300
        with redirect_stdout(io.StringIO()):
            self.assertEqual(compare(old, new), ["p95_seek_ms"])

    def test_model_errors_count_as_misses_and_changed_failures_are_visible(self):
        failed = dict(id="two", error="parse failure")
        old = snapshot(dict(self.data, rows=[self.data["rows"][0], failed]))
        new = snapshot(dict(self.data, rows=[dict(id="one", passed=False), dict(id="two", passed=True)]))
        with redirect_stdout(io.StringIO()):
            self.assertEqual(compare(old, new), ["failed_rows"])

    def test_serial_jobs_keep_profiles_together_and_local_adapters_explicit(self):
        from run import jobs
        from types import SimpleNamespace
        from pathlib import Path
        args = SimpleNamespace(output=Path("out"), target="mac", profiles=["short", "call"], moonshine=False,
                               models=None, suites=["asr", "meetings", "duplex", "tts"], mlx=None)
        batch = list(jobs(args))
        self.assertEqual(len(batch), 7)
        self.assertEqual(batch[-2][-3:], ["--citations", "--output", args.output / "meetings/apple-citations.json"])
        self.assertEqual(batch[0][3:5], args.profiles)
        self.assertEqual(batch[-1][0], "tools/voice/duplex/run.sh")
        args.mlx = Path("local")
        args.moonshine = True
        self.assertEqual(len(list(jobs(args))), 10)
        args.suites = ["spoken"]
        args.spoken_replay = None
        [fresh] = jobs(args)
        self.assertEqual(fresh, ["tools/voice/asr/run.sh", "mac", "--spoken", "--output", args.output / "spoken"])
        args.spoken_replay = Path("previous")
        [replay] = jobs(args)
        self.assertEqual(replay, [*fresh, "--replay", args.spoken_replay.resolve()])
        args.suites = ["sov", "persona"]
        persona, sov = jobs(args)
        self.assertEqual(persona[-3:], ["persona", "--output", args.output / "persona"])
        self.assertEqual(sov[-4:], ["sov", "--short", "--output", args.output / "sov"])
        self.assertNotIn("--live", persona + sov)
