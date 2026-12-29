from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import tempfile
from unittest import TestCase, mock

import run
import litert_meetings as lite


class EngineTests(TestCase):
    def test_same_pin_reversed_order(self):
        with mock.patch.object(run, "measure", side_effect=lambda *args: dict(engine=args[-1], warm_ms=[1])) as measure, \
                mock.patch.object(run, "compare", side_effect=lambda a, b: (a["engine"], b["engine"])):
            pairs = run.run("engines", mock.Mock(), True)
        self.assertEqual(pairs, [("mlx-serve", "locals"), ("mlx-serve", "mlx")])
        self.assertEqual([c.args[-1] for c in measure.call_args_list], ["mlx", "locals", "mlx-serve"])
        self.assertEqual(len({c.args[2] for c in measure.call_args_list}), 1)

    def test_shared_warm_cases_exclude_failures_from_any_backend(self):
        runs = {"a": {"warm_ms": [1, 2, 3]}, "b": {"warm_ms": [None, 5, 6]}, "c": {"warm_ms": [7, None, 9]}}
        with mock.patch.object(run, "compare"):
            run.engine_pairs(runs, list(runs))
        self.assertEqual(runs["a"]["shared_success"], {"count": 1, "median_ms": 3})
        self.assertEqual(runs["b"]["shared_success"], {"count": 1, "median_ms": 6})

    def test_protocol_and_paging(self):
        fixture = run.PI / "cases.json"
        manifest = run.read(run.TOOLS / run.MATRIX["mac"]["qwen35-4b"])
        data = dict(complete=True, fixtureSha256=hashlib.sha256(fixture.read_bytes()).hexdigest(),
                    results=[dict(case=c["id"], repeat=i, milliseconds=10, passed=True)
                             for i in range(2) for c in run.read(fixture)["cases"]],
                    ownedWorkerReleased=True, checkpoint=manifest, engine="mlx-serve", capabilityRouting=False,
                    hostBefore=dict(chip="test", os="test", ramBytes=1000), runnerSha256="runner", routingSha256=None,
                    settings=dict(cacheGB=1), versions={}, serverReadySeconds=1, loadSeconds=None,
                    summary=dict(gpuPeakMB=None, rssMaxObservedMB=100), cleanPerformanceRun=True,
                    pagingDelta=dict(Swapins=0, Swapouts=0, Pageouts=0), serverSha256="worker")
        def result(engine, pin):
            return run.contracts("engines", data, fixture, "model", pin, engine)
        ref = result("mlx-serve", manifest)
        with self.assertRaisesRegex(ValueError, "protocol"):
            result("locals", manifest)
        data.update(engine="locals", cleanPerformanceRun=False)
        data["results"][-1].update(milliseconds=1, passed=False)
        pair = run.compare(ref, result("locals", manifest))
        self.assertEqual(pair["matched_warm"]["count"], 21)
        self.assertFalse(pair["matched_warm"]["both_paging_free"])
        self.assertEqual(pair["status"], "regression")
        data["checkpoint"] = dict(manifest, revision="other")
        with self.assertRaisesRegex(ValueError, "protocol"):
            run.compare(ref, result("locals", data["checkpoint"]))

    def test_cache_coverage_is_token_weighted(self):
        def row(cached, tokens):
            return dict(repeat=1, raw=dict(usage=dict(prompt_tokens=tokens, prompt_tokens_details=dict(cached_tokens=cached))))
        self.assertEqual(run.cache_fraction([dict(repeat=0), row(5, 10), row(0, 40)]), 0.1)
        self.assertIsNone(run.cache_fraction([row(0, 1), dict(repeat=1)]))
        with self.assertRaisesRegex(ValueError, "cache"):
            run.cache_fraction([row(2, 1)])

    def test_litert_file_pin(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "weights"
            path.write_bytes(b"test")
            pin = dict(name=path.name, sha256=hashlib.sha256(b"test").hexdigest())
            self.assertEqual(lite.verified_model(path.parent, pin), path)
            path.write_bytes(b"changed")
            with self.assertRaisesRegex(ValueError, "digest"):
                lite.verified_model(path.parent, pin)

    def test_litert_quality_and_transport(self):
        @dataclass
        class Timing:
            last_prefill_token_count: int

        engine = mock.MagicMock()
        conversation = engine.create_conversation.return_value.__enter__.return_value
        conversation.send_message.return_value = json.dumps(dict(answer="S2", speaker="S2", second=31))
        conversation.get_benchmark_info.return_value = Timing(123)
        fixtures = json.loads(lite.bench.FIXTURES.read_text())[:1]
        summary, rows = lite.evaluate(engine, mock.Mock(), fixtures)
        self.assertEqual(summary["passed"], 1)
        self.assertEqual(rows[0]["timing"]["last_prefill_token_count"], 123)
        self.assertFalse(engine.create_conversation.call_args.kwargs["automatic_tool_calling"])
        conversation.send_message.return_value = "invalid"
        summary, rows = lite.evaluate(engine, mock.Mock(), fixtures)
        self.assertEqual(summary["errors"], len(rows))
        conversation.send_message.side_effect = RuntimeError("disconnected")
        with self.assertRaisesRegex(RuntimeError, "Incomplete"):
            lite.evaluate(engine, mock.Mock(), fixtures)

    def test_all_gemma_pairs_use_matching_meetings(self):
        config = run.read(run.HERE / "litert.json")
        manifest = run.read(run.PI / "gemma4-e2b-manifest.json")
        expected = list(lite.bench.cases(run.read(lite.bench.FIXTURES)))

        def fake_execution(args, log):
            backend, output = args[3], args[5]
            output.mkdir()
            for mode in ("first", "warm"):
                responses = iter(json.dumps(row[-1]) for row in expected)
                summary, rows = lite.bench.evaluate(run.read(lite.bench.FIXTURES), lambda request: next(responses))
                data = dict(suite="meetings", version=1, platform="Darwin", host=run.host(), arch="arm64", macos=run.host()["macOS"],
                            parent_run=args[-1], interpreter_platform="Darwin-Mach-O" if backend=="mlx" else "Darwin", model=backend, mode=mode,
                            checkpoint=config["files"].get(backend, lite.mlx_identity(manifest)),
                            runtime=config["api"], dispatch=config["sdk"], init_ms=5, rows=rows,
                            fixture_sha256=hashlib.sha256(lite.bench.FIXTURES.read_bytes()).hexdigest(),
                            summary=summary)
                (output / (mode + ".json")).write_text(json.dumps(data))

        env = dict(BANANA_EVAL_LITERT_PYTHON="litert", BANANA_EVAL_PYTHON="mlx", BANANA_EVAL_LITERT_MODELS="models")
        with tempfile.TemporaryDirectory() as folder, mock.patch.dict(run.os.environ, env), \
                mock.patch.object(run, "host", return_value={"macOS":"27.2","ram":32,"chip":"test","model":"local"}), mock.patch.object(run, "execute", side_effect=fake_execution) as calls:
            pairs = run.litert_pairs(Path(folder), True)
        self.assertEqual([c.args[0][3] for c in calls.call_args_list], ["npu", "gpu", "mlx"])
        self.assertEqual(len(pairs), 6)
        self.assertEqual([p["reference"]["model"] for p in pairs[:3]], ["mlx", "mlx", "gpu"])
        self.assertTrue(all(p["matched_warm"] is None for p in pairs[:3]))
        self.assertTrue(all(p["matched_warm"]["count"] == len(expected) for p in pairs[3:]))
