from contextlib import redirect_stdout
from hashlib import sha256
import io
import json
from pathlib import Path
import tempfile
import unittest

if __package__:
    from . import bench, fences
else:
    import bench
    import fences


def wrap(text):
    return "```json\n" + text + "\n```"


class FenceTest(unittest.TestCase):
    def setUp(self):
        data = bench.FIXTURES.read_bytes()
        self.fixtures = json.loads(data)
        self.checksum = sha256(data).hexdigest()
        self.answers = [json.dumps(expected) for *_, expected in bench.cases(self.fixtures)]

    def strict(self, replies):
        responses = iter(replies)

        def generate(_):
            response = next(responses, None)
            if response is None:
                raise TimeoutError("missing")
            return response

        summary, rows = bench.evaluate(self.fixtures, generate)
        return dict(suite="meetings", version=1, model="test", mode="text", fixture_sha256=self.checksum,
                    summary=summary, rows=rows)

    def test_plain_and_fenced_keep_original_text_and_timing(self):
        replies = [wrap(answer) if i % 2 else answer for i, answer in enumerate(self.answers)]
        replies[0] = " \r\n```JSON\r\n" + self.answers[0] + "\r\n```\n"
        source = self.strict(replies)
        before = json.dumps(source)
        result = fences.rescore(source)
        self.assertEqual(json.dumps(source), before)
        self.assertEqual(result["profile"], "json-fence")
        self.assertGreater(source["summary"]["errors"], 0)
        self.assertEqual(result["summary"]["passed"], len(replies))
        self.assertEqual(result["summary"]["errors"], 0)
        self.assertEqual(result["summary"], bench.summarize(result["rows"]))
        for old, new in zip(source["rows"], result["rows"], strict=True):
            self.assertEqual((old["raw"], old["ms"]), (new["raw"], new["ms"]))
            self.assertEqual("error" in old, new["unwrapped"])

    def test_prose_multiple_blocks_missing_and_malformed_replies_remain_errors(self):
        reply = wrap(self.answers[0])
        malformed = [
            "Result\n" + reply, reply + "\nThanks", reply + "\n" + reply, wrap(reply),
            reply[:-1], reply.replace("```json", "```"), reply.replace("json", "python"),
            wrap('{"answer":"a","answer":"b","speaker":"S2","second":31}'),
            wrap('{"answer":"a","speaker":"S2","second":true}'),
            wrap('{"answer":"a","speaker":"S2","second":31,"tool_calls":[]}'),
            wrap('{"answer":"a","speaker":"S2","second":31'), "", None,
        ]
        source = self.strict(malformed)
        for index, flag in enumerate((dict(truncated=True), dict(complete=False)), start=len(malformed)):
            source["rows"][index].update(raw=wrap(self.answers[index]), **flag)
        result = fences.rescore(source)
        self.assertEqual(result["summary"]["passed"], 0)
        self.assertEqual(result["summary"]["errors"], len(self.answers))
        self.assertEqual(result["summary"]["total"], len(self.answers))
        self.assertEqual(result["rows"][-1]["error"], "missing")
        self.assertNotIn("raw", result["rows"][-1])

    def test_valid_schema_does_not_confer_a_correct_answer_or_source(self):
        source = self.strict(self.answers)
        for index, change in enumerate((dict(answer="other"), dict(speaker="other"), dict(second=-999))):
            source["rows"][index]["raw"] = wrap(json.dumps(dict(json.loads(self.answers[index]), **change)))
        result = fences.rescore(source)
        self.assertEqual(result["summary"]["errors"], 0)
        self.assertEqual(result["summary"]["passed"], len(self.answers) - 3)
        self.assertFalse(result["rows"][0]["answer"])
        self.assertFalse(result["rows"][1]["speaker"])
        self.assertFalse(result["rows"][2]["evidence"])

    def test_require_strict_matching_suite_and_ordered_cases(self):
        source = self.strict(self.answers)
        rows = source["rows"]
        changes = [dict(suite="tts"), dict(version=2), dict(fixture_sha256="0" * 64), dict(profile="json-fence"),
                   dict(rows=rows[1:]), dict(rows=rows + rows[:1]), dict(rows=list(reversed(rows))),
                   dict(rows=[rows[1], *rows[1:]]), dict(rows=[dict(rows[0], expected={}), *rows[1:]])]
        for change in changes:
            with self.subTest(field=next(iter(change))), self.assertRaises(ValueError):
                fences.rescore(dict(source, **change))

    def test_cli_uses_fresh_outputs_for_identical_input_filenames(self):
        with tempfile.TemporaryDirectory() as tmp, redirect_stdout(io.StringIO()):
            root = Path(tmp)
            target = root / "diagnostic"
            inputs = [root / model / "meetings.json" for model in ("first", "second")]
            for path in inputs:
                path.parent.mkdir()
                path.write_text(json.dumps(dict(self.strict(self.answers), model=path.parent.name)))
            strict = [path.read_bytes() for path in inputs]
            args = ["--output", str(target), *map(str, inputs)]
            fences.main(args)
            results = [json.loads(path.read_bytes()) for path in sorted(target.glob("*.json"))]
            self.assertEqual([result["model"] for result in results], ["first", "second"])
            self.assertEqual([path.read_bytes() for path in inputs], strict)
            with self.assertRaises(FileExistsError):
                fences.main(args)
