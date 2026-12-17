import json
from hashlib import sha256
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from meetings import bench
from report import compare, label, snapshot
import spoken


class SpokenMeetings(unittest.TestCase):
    def setUp(self):
        self.source = bench.FIXTURES.read_bytes()
        self.meetings = json.loads(self.source)
        self.observations = [dict(model="test", clip=key, seconds=.1, result=dict(text=text, capped=0))
                             for key, _, text in spoken.questions(self.meetings)]

    def test_followup_uses_recognized_context_and_preserves_ground_truth(self):
        self.observations[0]["result"]["text"] = "Changed question"
        edited, stats = spoken.substitute(self.meetings, self.observations, "test")
        cases = list(bench.cases(edited))
        self.assertEqual(len(cases), 24)
        self.assertEqual(json.loads(cases[1][2]["messages"][0]["text"])["priorQuestion"], "Changed question")
        self.assertGreater(stats[cases[0][0]]["wer_errors"], 0)
        self.assertEqual([c[3] for c in cases], [c[3] for c in bench.cases(self.meetings)])
        self.assertEqual(self.meetings, json.loads(self.source))

    def test_missing_reordered_truncated_and_empty_transcripts_fail(self):
        rows = self.observations
        for sample in [rows[1:], rows[:-1], rows[::-1], rows + rows[:1]]:
            with self.assertRaises(ValueError):
                spoken.substitute(self.meetings, sample, "test")
        for change in [dict(seconds=float("nan")), dict(result=dict(text=" ", capped=0)),
                       dict(result=dict(text="partial", capped=1)), dict(model="another")]:
            with self.assertRaises(ValueError):
                spoken.substitute(self.meetings, [rows[0] | change, *rows[1:]], "test")

    def test_audio_replay_preserves_every_file_and_checks_hashes(self):
        root = Path(self.enterContext(TemporaryDirectory()))
        paths, hashes = spoken.prepare_audio(self.source, root, None, lambda p, q: p.write_text(q))
        report = dict(suite="spoken-meetings", version=1, input="typed", audio=hashes,
                      fixture_sha256=sha256(self.source).hexdigest())
        (root / "typed.json").write_text(json.dumps(report))
        new = root / "copy"
        new.mkdir()
        self.assertEqual(spoken.prepare_audio(self.source, new, root, None)[1], hashes)
        paths[-1].write_text("corrupted")
        with self.assertRaises(ValueError):
            spoken.prepare_audio(self.source, new, root, None)

    def test_compare_and_snapshot_preserve_regressions_without_content(self):
        rows = [dict(id="first", expected={}, passed=False), dict(id="second", expected={}, passed=True)]
        baseline = [dict(row, passed=not row["passed"]) for row in rows]
        stats = {r["id"]: dict(wer_errors=1, words=3, decode_ms=40) for r in rows}
        changes = spoken.compare(rows, baseline, stats)
        self.assertEqual(changes["lost"], ["first"])
        self.assertEqual(changes["gained"], ["second"])
        data = dict(suite="spoken-meetings", model="apple", mode="structured", input="test",
                    version=1, fixture_sha256="a"*64, audio={r["id"]: "b"*64 for r in rows},
                    rows=rows, summary=dict(changes, total=2, passed=1))
        original = snapshot(data)
        self.assertNotIn("first", str(original))
        self.assertNotEqual(label(original), label(snapshot(dict(data, input="typed"))))
        data["audio"]["first"] = "c"*64
        with self.assertRaises(ValueError):
            compare(original, snapshot(data))
