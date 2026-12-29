from datetime import datetime, timezone
import hashlib
import io
from pathlib import Path
import tempfile
from unittest import TestCase, mock

import discover
import run


class Discovery(TestCase):
    def test_scan_follows_cursor_and_preserves_the_publisher(self):
        import json
        now = datetime.now(timezone.utc)
        def response(name, link=""):
            item = dict(id=f"example/{name}", sha="a"*40, lastModified=now.isoformat(),
                        createdAt=now.isoformat(), tags=["gguf"])
            stream = io.BytesIO(json.dumps([item]).encode())
            stream.headers = {"Link": link}
            return stream
        link = '<https://example.invalid/?author=other&cursor=abc>; rel="next"'
        with mock.patch.object(discover, "urlopen", side_effect=[response("one", link), response("two")]) as get:
            items, error = discover.scan("example", now)
        self.assertIsNone(error)
        self.assertEqual(len(items), 2)
        self.assertTrue(all(i["newRepository"] and i["gguf"] for i in items))
        self.assertIn("https://huggingface.co/api/models?author=example", get.call_args.args[0])
        self.assertIn("cursor=abc", get.call_args.args[0])
        with mock.patch.object(discover, "urlopen", side_effect=[response("one", link), response("one", link)]):
            items, error = discover.scan("example", now)
        self.assertIn("repeated", error)
        self.assertEqual(len(items), 1)

    def test_summary_covers_new_publishers_before_repeated_variants(self):
        rows = [dict(repo=f"one/v{i}", newRepository=False) for i in range(12)]
        fresh = dict(repo="two/fresh", newRepository=True)
        result = discover.highlights(rows + [fresh])
        self.assertEqual(result, [fresh] + rows[:7])

    def test_untagged_previews_and_other_roles(self):
        now = datetime.now(timezone.utc)
        tags = [None, "automatic-speech-recognition", "text-to-speech", "text-generation", "image-text-to-text",
                "text-classification", "feature-extraction"]
        feed = [dict(id=f"publisher/m{i}", sha="a"*40, lastModified=now.isoformat(), pipeline_tag=tag)
                for i, tag in enumerate(tags)]
        with mock.patch.object(discover, "feed", return_value=feed):
            items, error = discover.scan("publisher", now)
        self.assertIsNone(error)
        self.assertEqual([r["roles"] for r in items],
                         [["triage"], ["stt"], ["tts"], ["llm", "decision"], ["vision", "llm"],
                          ["decision"], ["retrieval"]])

    def test_missing_metadata_is_visible(self):
        with mock.patch.object(discover, "feed", return_value=[]):
            self.assertTrue(discover.scan("publisher", datetime.now(timezone.utc))[1])


class Screening(TestCase):
    def test_virtual_host_refused(self):
        with mock.patch("platform.machine", return_value="arm64"), mock.patch("platform.system", return_value="Darwin"), \
                mock.patch("subprocess.check_output", return_value="1"):
            with self.assertRaisesRegex(ValueError, "Virtual"):
                run.host()

    def test_prior_voice_evidence(self):
        snapshot = run.read(run.ROOT / "docs/design/voice-evals-2026-12-12.json")
        pair, = run.voice_pairs("tts", snapshot)
        self.assertEqual(pair["gained"], [7, 19, 31])
        self.assertEqual(pair["status"], "review")
        stt = list(run.voice_pairs("stt", snapshot))
        dictation = [pair for pair in stt if pair["task"] == "dictation"]
        timed = [pair for pair in stt if pair["task"] == "timed transcription"]
        self.assertEqual(len(timed), 6)
        self.assertEqual(len(dictation), 2)
        self.assertEqual({pair["reference"]["model"] for pair in timed}, {"parakeet"})
        self.assertEqual({pair["reference"]["model"] for pair in dictation}, {"nano-clean"})
        self.assertEqual({pair["candidate"]["model"] for pair in dictation}, {"parakeet", "nano-verbatim"})
        self.assertEqual(timed[0]["status"], "regression")
        self.assertGreater(len(timed[0]["gained"]), len(timed[0]["lost"]))
        snapshot["tts phonon"]["judge"] = "different"
        with self.assertRaisesRegex(ValueError, "judge"):
            list(run.voice_pairs("tts", snapshot))
        del snapshot["tts phonon"]
        with self.assertRaises(KeyError):
            list(run.voice_pairs("tts", snapshot))

    def device(self, model):
        fixture = run.DEVICE / "requests.json"
        data = run.read(run.ROOT / f"docs/research/pi-apple-host-results/ipad-{model}-actions.json")
        sample = dict(thermal=0, lowPower=False, availableBytes=100, footprintBytes=20)
        data.update(hardware="iPadTest", initial=sample, ramBytes=1000, simulator=False,
                    fixtureSha256=hashlib.sha256(fixture.read_bytes()).hexdigest())
        for row in data["results"]:
            row["sample"] = sample
        return data, fixture, model, data.get("modelManifest")

    def test_prior_ipad_intents_with_synthetic_instrumentation(self):
        a, b = (run.contracts("ipad", *self.device(model)) for model in ("apple", "lfm350"))
        pair = run.compare(a, b)
        self.assertEqual(pair["status"], "regression")
        self.assertEqual(len(pair["lost"]), 6)
        self.assertEqual(len(pair["gained"]), 2)
        self.assertEqual(pair["matched_warm"]["count"], 6)
        b["hardware"]["os"] = "different"
        with self.assertRaisesRegex(ValueError, "hardware"):
            run.compare(a, b)

    def test_bad_device_evidence(self):
        args = self.device("apple")
        for change in (dict(simulator=True), dict(complete=False), dict(fixtureSha256="old"),
                       dict(results=args[0]["results"][:-1]), dict(results=args[0]["results"][::-1])):
            with self.assertRaises(ValueError):
                run.contracts("ipad", dict(args[0], **change), *args[1:])
        with self.assertRaises(ValueError):
            run.contracts("iphone", *args)

    def test_decision_requires_routing(self):
        fixture = run.PI / "routing-fresh-v1.json"
        manifest = run.read(run.TOOLS / run.MATRIX["mac"]["qwen35-4b"])
        data = dict(complete=True, fixtureSha256=hashlib.sha256(fixture.read_bytes()).hexdigest(),
                    results=[dict(case=c["id"], repeat=i, milliseconds=1, passed=True)
                             for i in range(2) for c in run.read(fixture)["cases"]],
                    ownedWorkerReleased=True, checkpoint=manifest, engine="locals", capabilityRouting=False)
        with self.assertRaisesRegex(ValueError, "protocol"):
            run.contracts("decision", data, fixture, "qwen35-4b", manifest)

    def test_incomplete_suite_preserves_following_measurements(self):
        snapshot = run.read(run.ROOT / "docs/design/voice-evals-2026-12-12.json")
        pairs = list(run.voice_pairs("tts", snapshot))
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder) / "run"
            with mock.patch.object(run, "host", return_value=dict(model="Mac", chip="arm64", macOS="test")), mock.patch("sys.stdout", io.StringIO()), \
                    mock.patch.object(run, "run", side_effect=[ValueError("adapter error"), pairs]), \
                    mock.patch("sys.argv", ["run.py", "llm", "tts", "--output", str(output)]):
                self.assertEqual(run.main(), 1)
            summary = run.read(output / "summary.json")
            self.assertEqual(summary["incomplete"], ["llm"])
            self.assertEqual(summary["runs"]["tts"], pairs)
            self.assertIn("adapter error", (output / "llm.error").read_text())

    def test_schedule_order(self):
        with mock.patch.object(run, "measure", return_value={}) as measure, \
                mock.patch.object(run, "compare"), mock.patch("sys.stdout", io.StringIO()):
            run.run("llm", mock.Mock(), True)
        self.assertEqual([c.args[1] for c in measure.call_args_list], list(reversed(run.MATRIX["mac"])))

class LocalIdentity(TestCase):
    def test_platform(self):
        host=dict(model='physical',chip='test',ram=32,macOS='27.2')
        d=dict(platform='Darwin',arch='arm64',macos='27.2',host=host,parent_run='a',interpreter_platform='macOS-27.2-arm64-arm-64bit')
        run.verify_local_identity(d,host,'a')
        run.verify_local_identity(dict(d,interpreter_platform=d['interpreter_platform']+'-Mach-O'),host,'a')
        for edit in [dict(host=dict(host,ram=16)),dict(macos='27.1'),dict(arch='x86_64'),dict(parent_run='b'),dict(platform='Linux'),dict(interpreter_platform=None)]:
            self.assertRaises(ValueError,run.verify_local_identity,d|edit,host,'a')
