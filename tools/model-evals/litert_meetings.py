import argparse
from contextlib import contextmanager
from dataclasses import asdict
import hashlib
from importlib.metadata import version
import json
from pathlib import Path
import platform
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "voice"))
from meetings import bench


def verified_model(folder, pin):
    path = folder / pin["name"]
    with path.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != pin["sha256"]:
            raise ValueError("LiteRT checkpoint digest mismatch")
    return path


def evaluate(engine, api, fixtures):
    telemetry = []

    def generate(request):
        with engine.create_conversation(
            system_message=request["instructions"], automatic_tool_calling=False,
            sampler_config=api.SamplerConfig(temperature=0, top_k=1),
            thinking_config=api.ThinkingConfig(enable_thinking=False),
            max_output_tokens=request["maxTokens"],
        ) as conversation:
            response = conversation.send_message(request["messages"][0]["text"])
            telemetry.append(asdict(conversation.get_benchmark_info()))
            return str(response)

    summary, rows = bench.evaluate(fixtures, generate)
    if len(telemetry) != len(rows) or any("raw" not in row for row in rows):
        raise RuntimeError("Incomplete LiteRT inference")
    for row, timing in zip(rows, telemetry, strict=True):
        row["timing"] = timing
    return summary, rows


def mlx_identity(manifest):
    return dict(repo=manifest["repo"], revision=manifest["revision"])


@contextmanager
def runner(args, config, context=4096):
    if args.backend == "mlx":
        manifest = json.loads((HERE.parent / "pi-evaluation/gemma4-e2b-manifest.json").read_text())
        folder = args.folder / "gemma4-e2b"
        for name, entry in manifest["files"].items():
            verified_model(folder, dict(name=name, sha256=entry["sha256"]))
        if any(p.name not in manifest["files"] for p in folder.glob("*.safetensors")):
            raise ValueError("Unexpected MLX weight file")
        started = time.perf_counter()
        generate = bench.mlx_adapter(folder)
        yield mlx_identity(manifest), version("mlx-lm"), None, started, lambda fixtures: bench.evaluate(fixtures, generate)
        return

    if version("litert-lm-api-nightly") != config["api"] or version("ai-edge-litert-sdk-apple-coreai-nightly") != config["sdk"]:
        raise ValueError("Use the reviewed LiteRT versions")
    pin = config["files"][args.backend]
    path = verified_model(args.folder, pin)
    import litert_lm as api

    cache = args.output / "cache"
    cache.mkdir()
    backend = api.Backend.NPU() if args.backend == "npu" else api.Backend.GPU()
    started = time.perf_counter()
    with api.Engine(str(path), backend=backend, max_num_tokens=context, cache_dir=str(cache),
                    enable_benchmark=True, vision_backend=api.Backend.GPU(), audio_backend=api.Backend.CPU()) as engine:
        yield pin, config["api"], config["sdk"], started, lambda fixtures: evaluate(engine, api, fixtures)


def platform_fields():
    def sysctl(key):
        return subprocess.check_output(['sysctl','-n',key],text=True).strip()
    if platform.system()!='Darwin' or platform.machine()!='arm64' or sysctl('kern.hv_vmm_present')!='0':
        raise ValueError('physical Apple silicon required')
    return dict(platform=platform.system(),macos=platform.mac_ver()[0],arch=platform.machine(),
                host=dict(model=sysctl('hw.model'),chip=sysctl('machdep.cpu.brand_string'),
                          ram=int(sysctl('hw.memsize')),macOS=platform.mac_ver()[0]),
                interpreter_platform=platform.platform())


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("backend", choices=["gpu", "npu", "mlx"])
    parser.add_argument("folder", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument('--parent-run')
    args = parser.parse_args()
    config = json.loads((HERE / "litert.json").read_text())
    identity=platform_fields()
    args.output.mkdir(parents=True)
    data = bench.FIXTURES.read_bytes()
    with runner(args, config) as (pin, runtime, dispatch, started, evaluate_pass):
        init_ms = (time.perf_counter() - started) * 1000
        for mode in ("first", "warm"):
            summary, rows = evaluate_pass(json.loads(data))
            report = dict(suite="meetings", version=1, model="Gemma-4-E2B-" + args.backend,
                          mode=mode, **identity, parent_run=args.parent_run, summary=summary, rows=rows,
                          init_ms=init_ms, checkpoint=pin, runtime=runtime, dispatch=dispatch,
                          fixture_sha256=hashlib.sha256(data).hexdigest())
            with (args.output / (mode + ".json")).open("x") as stream:
                json.dump(report, stream, indent=2, allow_nan=False)
            if any("raw" not in row for row in rows):
                raise RuntimeError("Incomplete meeting inference")


if __name__ == "__main__":
    main()
