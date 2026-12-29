import argparse
import contextlib
from datetime import datetime, timezone
import hashlib
import io
import json
import math
import os
from pathlib import Path
import platform
import plistlib
from statistics import median
import subprocess
import sys
import traceback
import uuid

HERE = Path(__file__).resolve().parent
TOOLS = HERE.parent
ROOT = TOOLS.parent
PI = TOOLS / "pi-evaluation"
DEVICE = TOOLS / "pi-model-bench"
sys.path.insert(0, str(TOOLS / "voice"))
import report as voice

MATRIX = json.loads((HERE / "matrix.json").read_text())
REPEATS = 2


def read(path):
    return json.loads(path.read_text())


def check(condition, message):
    if not condition:
        raise ValueError(message)


def host():
    check(platform.system() == "Darwin" and platform.machine() == "arm64", "Requires Apple silicon")
    def sysctl(key):
        return subprocess.check_output(["sysctl", "-n", key], text=True).strip()
    check(sysctl("kern.hv_vmm_present") == "0", "Virtual machines cannot qualify hardware")
    return dict(model=sysctl("hw.model"), chip=sysctl("machdep.cpu.brand_string"),
                ram=int(sysctl("hw.memsize")), macOS=platform.mac_ver()[0])


def compare(reference, candidate):
    before, after = reference["failed_rows"], candidate["failed_rows"]
    lost = sorted(set(after) - set(before))
    gained = sorted(set(before) - set(after))
    matched = None
    if reference["suite"] in voice.QUALITY:
        with contextlib.redirect_stdout(io.StringIO()):
            regressions = voice.compare(reference, candidate)
    else:
        for field in ("suite", "hardware", "fixture_sha256", "protocol"):
            check(reference[field] == candidate[field], f"Mismatched {field}")
        regressions = ["failed_rows"] if lost else []
    if "warm_ms" in reference:
        times = [(left, right) for left, right in zip(reference["warm_ms"], candidate["warm_ms"], strict=True)
                 if left is not None and right is not None]
        if times:
            matched = dict(count=len(times), reference_ms=median(left for left, _ in times),
                           candidate_ms=median(right for _, right in times),
                           median_delta_ms=median(right - left for left, right in times))
            if "clean_paging" in reference["summary"]:
                matched["both_paging_free"] = all(r["summary"]["clean_paging"] for r in (reference, candidate))
    return dict(reference=reference, candidate=candidate, lost=lost, gained=gained,
                matched_warm=matched, regressions=regressions, status="regression" if regressions else "review")


def voice_pairs(suite, snapshot):
    names = MATRIX[suite]
    if suite == "tts":
        for name in names[1:]:
            yield compare(snapshot["tts " + names[0]], snapshot["tts " + name])
        return
    for task, settings in MATRIX["speechTasks"].items():
        reference = settings["reference"]
        check(reference in names, "Missing speech reference")
        for profile in settings["profiles"]:
            runs = {name: snapshot[f"asr mac {profile} {name}"] for name in names}
            for name in names:
                if name != reference:
                    yield dict(compare(runs[reference], runs[name]), task=task)


def cache_fraction(rows):
    usages = [row.get("raw", {}).get("usage", {}) for row in rows if row["repeat"]]
    cached = [usage.get("prompt_tokens_details", {}).get("cached_tokens") for usage in usages]
    totals = [usage.get("prompt_tokens") for usage in usages]
    if not usages or any(type(v) is not int for v in cached + totals):
        return None
    check(all(0 <= c <= n for c, n in zip(cached, totals)), "Invalid prompt cache counters")
    return sum(cached) / sum(totals) if sum(totals) else None


def contracts(suite, data, fixture, model, manifest, engine="locals"):
    mobile = suite in ("iphone", "ipad")
    check(data["complete"] is True and not data.get("error"), "Incomplete inference")
    digest = hashlib.sha256(fixture.read_bytes()).hexdigest()
    check(data["fixtureSha256"] == digest, "Wrong fixture")
    cases = [case["id"] for case in read(fixture)["cases"]]
    expected = [(case, repeat) for repeat in range(REPEATS) for case in cases]
    rows = data["results"]
    check(cases and len(set(cases)) == len(cases) and
          [(r["case"], r["repeat"]) for r in rows] == expected, "Missing, duplicate or reordered cases")
    check(all("error" not in r and math.isfinite(r["milliseconds"]) and r["milliseconds"] >= 0 for r in rows),
          "Failed inference or timing")
    key = "toolContractPass" if mobile else "passed"
    check(all(type(r[key]) is bool for r in rows), "Unscored case")
    failed = [i for i, row in enumerate(rows, 1) if not row[key]]
    warm = [r["milliseconds"] for r in rows if r["repeat"]]
    metrics = dict(total=len(rows), passed=len(rows) - len(failed), first_ms=rows[0]["milliseconds"],
                   warm_median_ms=median(warm), warm_max_ms=max(warm))
    if mobile:
        check(data["simulator"] is False and data["hardware"].lower().startswith(suite)
              and data["backend"] == model and data.get("modelManifest") == manifest, "Wrong target or backend")
        hardware = {k: data[k] for k in ("hardware", "os", "ramBytes")}
        protocol = "intent capture"
        samples = [data["initial"], *(r["sample"] for r in rows)]
        metrics.update(max_thermal=max(s["thermal"] for s in samples),
                       low_power=any(s["lowPower"] for s in samples),
                       min_available_bytes=min(s["availableBytes"] for s in samples),
                       max_sampled_footprint_bytes=max(s["footprintBytes"] for s in samples),
                       load_ms=data.get("loadMilliseconds"))
    else:
        check(data["ownedWorkerReleased"] and data["checkpoint"] == manifest and data["engine"] == engine
              and data["capabilityRouting"] == (suite == "decision"), "Wrong Mac protocol or worker still active")
        hardware = {k: data["hostBefore"][k] for k in ("chip", "ramBytes", "os")}
        protocol = {k: data[k] for k in ("runnerSha256", "routingSha256", "settings", "versions")}
        if suite == "engines":
            check(data["settings"]["cacheGB"] == MATRIX["engines"]["cacheGB"], "Wrong cache budget")
            metrics["warm_cached_fraction"] = cache_fraction(rows)
            protocol["checkpoint"] = hashlib.sha256(json.dumps(manifest, sort_keys=True).encode()).hexdigest()
        else:
            protocol["engine"] = engine
        metrics.update(ready_s=data["serverReadySeconds"], load_s=data["loadSeconds"], gpu_peak_mb=data["summary"]["gpuPeakMB"],
                       rss_mb=data["summary"]["rssMaxObservedMB"],
                       clean_paging=data["cleanPerformanceRun"] and data["pagingDelta"] == dict(Swapins=0, Swapouts=0, Pageouts=0))
    identity = {} if mobile else {"engine": engine}
    if not mobile and engine == "mlx-serve":
        identity["server_sha256"] = data["serverSha256"]
    return dict(**identity, suite=suite, model=model, revision=manifest["revision"] if manifest else data["os"],
                hardware=hardware, fixture_sha256=digest, protocol=protocol, summary=metrics, failed_rows=failed,
                warm_ms=[r["milliseconds"] if r[key] else None for r in rows if r["repeat"]])


def execute(args, log):
    with log.open("x") as stream:
        subprocess.run(args, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT, check=True)


def measure(suite, model, pin, directory, engine="locals"):
    output = directory / ((engine if suite == "engines" else model) + ".json")
    mobile = suite in ("iphone", "ipad")
    manifest = read(TOOLS / pin) if pin else None
    weights = Path(os.environ["BANANA_EVAL_MODELS"]).resolve() / model if pin else None
    if mobile:
        fixture = DEVICE / "requests.json"
        app = Path(os.environ["BANANA_EVAL_APP"]).resolve()
        info = plistlib.loads((app / "Info.plist").read_bytes())
        check(info["BenchmarkConfiguration"] == "Release" and info["DTPlatformName"] == "iphoneos",
              "Use a physical-device Release build")
        check((app / "requests.json").read_bytes() == fixture.read_bytes(), "Stale app fixture")
        args = [sys.executable, "-B", DEVICE / "run-device.py", os.environ["BANANA_EVAL_" + suite.upper()],
                app, model]
        if pin:
            args.extend(["--model", weights, "--manifest", TOOLS / pin])
    else:
        fixture = PI / ("routing-fresh-v1.json" if suite == "decision" else "cases.json")
        args = [sys.executable, "-B", PI / "benchmark.py", "--engine", engine, "--model", weights,
                "--python", os.environ["BANANA_EVAL_PYTHON"], "--manifest", TOOLS / pin, "--fixture", fixture]
        if suite == "engines":
            args.extend(["--cache-gb", str(MATRIX["engines"]["cacheGB"])])
        if engine == "mlx-serve":
            args.extend(["--mlx-serve", os.environ["BANANA_EVAL_MLX_SERVE"]])
        if suite == "decision":
            args.append("--capability-routing")
    execute([*args, "--repeats", str(REPEATS), "--output", output], output.with_suffix(".log"))
    if mobile:
        execute([sys.executable, "-B", DEVICE / "analyze-results.py", output], output.with_suffix(".score.log"))
    result = contracts(suite, read(output), fixture, model, manifest, engine)
    if mobile:
        with (app / info["CFBundleExecutable"]).open("rb") as binary:
            result["protocol"] = hashlib.file_digest(binary, "sha256").hexdigest()
    return result


def verify_local_identity(data, expected, batch):
    check(bool(batch) and data.get("parent_run")==batch and data.get("platform")=="Darwin"
          and data.get("arch")=="arm64" and data.get("host")==expected
          and data.get("macos")==expected["macOS"] and bool(data.get("interpreter_platform")),
          "Mismatched host or run")


def litert_pairs(directory, reverse):
    batch=uuid.uuid4().hex
    identity=host()
    config = read(HERE / "litert.json")
    from litert_meetings import bench, mlx_identity
    pins = dict(config["files"], mlx=mlx_identity(read(PI / "gemma4-e2b-manifest.json")))
    fixture = hashlib.sha256(bench.FIXTURES.read_bytes()).hexdigest()
    expected = [key for key, *_ in bench.cases(read(bench.FIXTURES))]
    runs = {}
    backends = ["mlx", "gpu", "npu"]
    for backend in backends[::-1] if reverse else backends:
        output = directory / backend
        interpreter = "BANANA_EVAL_PYTHON" if backend == "mlx" else "BANANA_EVAL_LITERT_PYTHON"
        execute([os.environ[interpreter], "-B", HERE / "litert_meetings.py",
                 backend, os.environ["BANANA_EVAL_LITERT_MODELS"], output, "--parent-run", batch], output.with_suffix(".log"))
        runs[backend] = {}
        for mode in ("first", "warm"):
            data = read(output / (mode + ".json"))
            verify_local_identity(data, identity, batch)
            check(data["checkpoint"] == pins[backend] and data["mode"] == mode
                  and data["fixture_sha256"] == fixture and [row["id"] for row in data["rows"]] == expected
                  and all("raw" in row for row in data["rows"]), "Wrong or incomplete meeting evidence")
            if backend != "mlx":
                check(data["runtime"] == config["api"] and data["dispatch"] == config["sdk"],
                      "Wrong LiteRT configuration")
            entry = voice.snapshot(data)
            entry.update(interpreter_platform=data["interpreter_platform"],parent_run=batch,
                         init_ms=data["init_ms"], checkpoint=data["checkpoint"], runtime=data["runtime"],
                         dispatch=data["dispatch"])
            if mode == "warm":
                entry["warm_ms"] = [row["ms"] if row.get("passed") else None for row in data["rows"]]
            runs[backend][mode] = entry
    return [dict(compare(runs[left][mode], runs[right][mode]), task="Gemma E2B meetings " + mode)
            for mode in ("first", "warm") for left, right in (("mlx", "gpu"), ("mlx", "npu"), ("gpu", "npu"))]


def engine_pairs(results, engines):
    entries = [results[name] for name in engines]
    pairs = [compare(entries[0], entry) for entry in entries[1:]]
    shared = [times for times in zip(*(entry["warm_ms"] for entry in entries), strict=True)
              if None not in times]
    if shared:
        for index, entry in enumerate(entries):
            entry["shared_success"] = dict(count=len(shared), median_ms=median(row[index] for row in shared))
    return pairs


def run(suite, directory, reverse):
    if suite in ("stt", "tts"):
        profiles = dict.fromkeys(p for task in MATRIX["speechTasks"].values() for p in task["profiles"])
        options = ["tts"] if suite == "tts" else ["asr", "--profiles", *profiles, "--models", *MATRIX["stt"]]
        execute([sys.executable, "-B", TOOLS / "voice/run.py", *options, "--output", directory],
                directory.with_suffix(".log"))
        return list(voice_pairs(suite, read(directory / "snapshot.json")))
    directory.mkdir()
    if suite == "litert":
        return litert_pairs(directory, reverse)
    if suite == "engines":
        config = MATRIX["engines"]
        model, engines = config["model"], config["backends"]
        check(len(set(engines)) == len(engines), "Duplicate engine")
        results = {}
        for engine in engines[::-1] if reverse else engines:
            results[engine] = measure(suite, model, MATRIX["mac"][model], directory, engine)
        return engine_pairs(results, engines)
    models = MATRIX["mobile" if suite in ("iphone", "ipad") else "mac"]
    names = list(models)
    results = {}
    for name in names[::-1] if reverse else names:
        results[name] = measure(suite, name, models[name], directory)
    return [compare(results[names[0]], results[name]) for name in names[1:]]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("suites", nargs="+", choices=["tts", "stt", "llm", "decision", "engines", "litert", "iphone", "ipad"])
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    machine = host()
    now = datetime.now(timezone.utc)
    directory = args.output.resolve()
    directory.mkdir(parents=True, exist_ok=False)
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    result = dict(host=machine, started=now.isoformat(), commit=commit,
                  runs={}, incomplete=list(args.suites))
    print("## On-device screening", machine["model"], machine["chip"], machine["macOS"])
    print("Timing is diagnostic. No automatic promotion.")
    for suite in args.suites:
        try:
            pairs = run(suite, directory / suite, now.isocalendar().week % 2 == 0)
            check(pairs, "No comparison")
            result["runs"][suite] = pairs
            result["incomplete"].remove(suite)
            for pair in pairs:
                a, b = pair["reference"], pair["candidate"]
                print(f"\n### {pair.get('task', suite)} {a.get('profile', '')} · {pair['status']}")
                for entry in (a, b):
                    metrics = dict(entry["summary"])
                    if "shared_success" in entry:
                        metrics["all_engines_correct"] = entry["shared_success"]
                    if "init_ms" in entry:
                        metrics["init_ms"] = entry["init_ms"]
                    print(f"- {entry['model']} {entry.get('engine', '')} {metrics['passed']}/{metrics['total']} · `{json.dumps(metrics)}`")
                if pair["matched_warm"]:
                    print(f"- Successful warm pairs {pair['matched_warm']}")
                print(f"- Lost {len(pair['lost'])}, gained {len(pair['gained'])}. Regressions {pair['regressions']}")
        except Exception:
            with (directory / (suite + ".error")).open("w") as stream:
                traceback.print_exc(file=stream)
            print(f"\n### {suite} incomplete")
        (directory / "summary.json").write_text(json.dumps(result, indent=2, allow_nan=False) + "\n")
    return int(bool(result["incomplete"]))


if __name__ == "__main__":
    sys.exit(main())
