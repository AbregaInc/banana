import hashlib
import io
import json
from pathlib import Path
import runpy
import sys
import tempfile
from unittest import TestCase, mock

HERE = Path(__file__).resolve().parent


class GGUFTests(TestCase):
    def setUp(self):
        scratch = HERE.parents[1] / ".build" / "test-scratch"
        scratch.mkdir(exist_ok=True, parents=True)
        directory = tempfile.TemporaryDirectory(dir=scratch)
        self.addCleanup(directory.cleanup)
        self.base = Path(directory.name)
        self.output = self.base / "report.json"
        self.file = self.base / "test.gguf"
        self.file.write_bytes(b"tiny")
        self.manifest = self.base / "manifest.json"
        self.pin = {"bytes": 4, "sha256": hashlib.sha256(b"tiny").hexdigest()}
        self.manifest.write_text(json.dumps({"files": {self.file.name: self.pin}}))
        self.args = ["benchmark.py", "--engine", "llama.cpp", "--model", str(self.base),
                     "--llama-server", sys.executable, "--python", sys.executable,
                     "--manifest", str(self.manifest), "--output", str(self.output),
                     "--cases", "identity", "--repeats", "1"]

    def invoke(self):
        with mock.patch.object(sys, "argv", self.args), mock.patch("socket.socket.connect_ex", return_value=1):
            runpy.run_path(str(HERE / "benchmark.py"))

    def test_untrusted_files_and_budget(self):
        with mock.patch("subprocess.Popen") as worker:
            self.file.write_bytes(b"oops")
            with self.assertRaisesRegex(SystemExit, "verification failed"):
                self.invoke()
            self.file.write_bytes(b"tiny")
            self.args += ["--memory-budget-gb", "0.000000001"]
            with self.assertRaisesRegex(SystemExit, "exceeds"):
                self.invoke()
            self.manifest.write_text(json.dumps({"files": {"../untrusted.gguf": self.pin}}))
            with self.assertRaisesRegex(SystemExit, "outside"):
                self.invoke()
            worker.assert_not_called()

    def test_shards_require_one_complete_checkpoint_and_combined_budget(self):
        first = "model-00001-of-00002.gguf"
        last = "model-00002-of-00002.gguf"
        other = "other-00002-of-00002.gguf"
        for name in [first, last, other]:
            (self.base / name).write_bytes(b"tiny")
        with mock.patch("subprocess.Popen") as launch:
            for names in [[first], [last], [first, other], [first, self.file.name]]:
                self.manifest.write_text(json.dumps({"files": dict.fromkeys(names, self.pin)}))
                with self.assertRaisesRegex(SystemExit, "shard set"):
                    self.invoke()
            self.manifest.write_text(json.dumps({"files": dict.fromkeys([last, first], self.pin)}))
            self.args += ["--memory-budget-gb", "0.000000007"]
            with self.assertRaisesRegex(SystemExit, "exceeds"):
                self.invoke()
            launch.assert_not_called()

    def test_reversed_shards_start_on_first_file(self):
        self.file = self.base / "model-00001-of-00002.gguf"
        last = self.base / "model-00002-of-00002.gguf"
        for path in (self.file, last):
            path.write_bytes(b"tiny")
        self.manifest.write_text(json.dumps({"files": dict.fromkeys([last.name, self.file.name], self.pin)}))
        self.check_launch()

    def test_scored_authenticated_request_and_release(self):
        self.check_launch()

    def check_launch(self):
        def respond(request, timeout):
            self.assertEqual(request.get_header("Authorization"), "Bearer " + launch.call_args.kwargs["env"]["LLAMA_API_KEY"])
            if request.full_url.endswith("/health"):
                return io.BytesIO(b'{"status":"ok"}')
            if request.full_url.endswith("/models"):
                return io.BytesIO(b'{"data":[{"id":"test"}]}')
            payload = json.loads(request.data)
            self.assertEqual(payload["seed"], 0)
            self.assertTrue(payload["tools"])
            return io.BytesIO(b'{"choices":[{"finish_reason":"stop","message":{"content":"Banana"}}]}')

        with mock.patch("subprocess.run", return_value=mock.Mock(returncode=0, stdout="{}")), \
                mock.patch("subprocess.Popen") as launch, mock.patch("urllib.request.urlopen", side_effect=respond):
            launch.return_value.poll.return_value = None
            self.invoke()
            command = launch.call_args.args[0]
            self.assertIn(str(self.file), command)
            self.assertIn("--no-context-shift", command)
            self.assertIn("127.0.0.1", command)
            launch.return_value.terminate.assert_called_once()
            report = json.loads(self.output.read_text())
            self.assertTrue(report["complete"])
            self.assertEqual(report["summary"]["passes"], 1)
            self.assertNotIn(launch.call_args.kwargs["env"]["LLAMA_API_KEY"], self.output.read_text())
