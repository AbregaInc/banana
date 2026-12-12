import argparse
from dataclasses import asdict
from hashlib import sha256
from importlib.metadata import version
import json
import math
import os
from pathlib import Path
import platform
import sys
import tempfile
import time

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from duplex import benchmark
from meetings import bench

if __package__:
    from . import short, sov, transcribe, weights
else:
    import short
    import sov
    import transcribe
    import weights


CASES = tuple(case for case in benchmark.CASES if case.prompt and not case.interruption)


def decoder(config, params):
    import mlx.nn as nn
    from mlx_lm.models import gemma4
    from mlx_lm.utils import infer_quant_config

    model = gemma4.Model(gemma4.ModelArgs(text_config=config["text_config"]))
    clean = model.sanitize(params)

    def quantization(path, layer):
        if path + ".scales" in clean:
            return infer_quant_config(path, layer, clean)
        return False

    nn.quantize(model, class_predicate=quantization)
    model.load_weights(list(clean.items()), strict=True)
    model.eval()
    return model


def splice(model, ids, audio):
    import mlx.core as mx

    first = ids.index(sov.AUDIO_TOKEN)
    after = first + len(audio)
    if ids.count(sov.AUDIO_TOKEN) != len(audio) or ids[first:after] != [sov.AUDIO_TOKEN] * len(audio):
        raise ValueError("Projected speech does not match placeholders")
    text = model.language_model.model
    tokens = text.embed_tokens(mx.array(ids))
    return mx.concatenate([tokens[:first], audio / text.embed_scale, tokens[after:]], axis=0)


def reply(tokens, ends, decode):
    result = []
    for token, _ in tokens:
        if token in ends:
            return decode(result).strip(), token != 50
        result.append(token)
    return decode(result).strip(), False


def generator(folder, params):
    import mlx.core as mx
    from mlx_lm.generate import generate_step
    from transformers import GemmaTokenizer

    config = json.loads((folder / "config.json").read_bytes())
    model = decoder(config, params)
    tokenizer = GemmaTokenizer.from_pretrained(str(folder), local_files_only=True)

    def generate(system, question, limit):
        embeddings = None
        if isinstance(question, bytes):
            samples = np.frombuffer(question, dtype="<i2").astype(np.float32) / 32768
            audio = sov.encode_audio(params, samples)
            ids = sov.prompt_tokens(tokenizer, system, len(audio))
            embeddings = splice(model, ids, audio)
        else:
            messages = [{"role": "system", "content": system}, {"role": "user", "content": question}]
            ids = tokenizer.apply_chat_template(messages, tokenize=True, add_generation_prompt=True,
                                                enable_thinking=False, return_dict=False)
        tokens = generate_step(mx.array(ids), model, max_tokens=limit, input_embeddings=embeddings)
        return reply(tokens, config["eos_token_id"], tokenizer.decode)

    return generate


def turns(generate, folder, speech_input=False, recognize=None):
    digest = sha256(benchmark.SYSTEM.encode())
    clips = {}
    for case in CASES:
        digest.update(json.dumps(asdict(case), sort_keys=True).encode())
        if speech_input:
            pcm = benchmark.speech(case.prompt, folder / f"{case.name}-question.wav")
            digest.update(sha256(pcm).digest())
            clips[case.name] = pcm
    transcribed = recognize(clips, folder) if speech_input and recognize else {}
    rows = []
    for case in CASES:
        question, stt_ms = (transcribed[case.name] if speech_input and recognize
                            else (clips.get(case.name, case.prompt), 0))
        start = time.perf_counter()
        text, complete = generate(benchmark.SYSTEM, question, 64)
        answer_ms = (time.perf_counter() - start) * 1000
        audible = False
        if speech_input and text:
            pcm = benchmark.speech(text, folder / f"{case.name}-reply.wav")
            audible = bool(benchmark.active(pcm).size)
        elapsed = stt_ms + (time.perf_counter() - start) * 1000
        replied = audible if speech_input else bool(text)
        passed = replied and complete and benchmark.correct_answer(case, [text])
        row = {"id": case.name, "passed": passed, "reply": text, "complete": complete,
               "replied": replied, "stt_ms": round(stt_ms, 2), "answer_ms": round(answer_ms, 2),
               "ms": round(elapsed, 2)}
        if transcribed:
            row["transcript"] = question
        rows.append(row)
        print(json.dumps(row), flush=True)
    delays = sorted(row["ms"] for row in rows)
    summary = {"total": len(rows), "passed": sum(r["passed"] for r in rows),
               "replies": sum(r["replied"] for r in rows),
               "p50_ms": delays[math.ceil(len(rows) * 0.5) - 1], "p95_ms": delays[math.ceil(len(rows) * 0.95) - 1]}
    return {"suite": "turns", "profile": "speech" if speech_input else "text",
            "fixture_sha256": digest.hexdigest(), "summary": summary, "rows": rows}


def meetings(generate):
    def complete(request):
        text, done = generate(request["instructions"], request["messages"][0]["text"], request["maxTokens"])
        print(".", end="", flush=True)
        if not done:
            raise ValueError("Incomplete response or tool request")
        return text

    data = bench.FIXTURES.read_bytes()
    summary, rows = bench.evaluate(json.loads(data), complete)
    return {"suite": "meetings", "fixture_sha256": sha256(data).hexdigest(), "summary": summary, "rows": rows}


def evaluate(key, folder, params, output, short_inputs=None, load_seconds=0):
    import mlx.core as mx

    start = time.perf_counter()
    generate = generator(folder, params)
    load_seconds += time.perf_counter() - start
    repo, revision = weights.MODELS[key]
    label = f"{repo}@{revision[:12]}"
    output.mkdir(parents=True)

    def save(name, report):
        report.setdefault("platform", platform.platform())
        report.update(version=1, model=label, mode=f"mlx-lm {version('mlx-lm')}",
                      peak_mlx_bytes=mx.get_peak_memory(), load_seconds=load_seconds)
        with (output / (name + ".json")).open("x") as target:
            json.dump(report, target, indent=2)
            target.write("\n")
        print(name, report["summary"], report["peak_mlx_bytes"], flush=True)

    save("text", turns(generate, output))
    result = meetings(generate)
    save("meetings", result)
    save("speech", turns(generate, output, True, transcribe.recognize if key == "persona" else None))
    if short_inputs:
        save("asr", short.evaluate(generate, short_inputs, output, label, load_seconds))
    return result["summary"]["errors"]


def main():
    parser = argparse.ArgumentParser(description="Run one pinned voice assistant checkpoint in memory on Apple silicon")
    parser.add_argument("model", choices=weights.MODELS)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--workers", type=int, choices=range(1, 13), default=8)
    parser.add_argument("--weights", type=Path, help="Read the pinned local checkpoint without downloading it")
    parser.add_argument("--short", action="store_true", help="Also run the short transcription suite with SOV")
    args = parser.parse_args()
    if args.output.exists():
        parser.error("Choose a fresh directory")
    source = args.weights
    if source is None and os.environ.get("BANANA_VOICE_MODELS"):
        source = Path(os.environ["BANANA_VOICE_MODELS"]) / args.model
    if source is not None and not source.is_dir():
        parser.error("Missing local checkpoint directory")
    if args.model == "persona":
        if args.short:
            parser.error("Only SOV supports direct transcription")
        transcribe.prepare()
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder)
        inputs = None
        if args.short:
            inputs = Path(os.environ.get("BANANA_VOICE_CACHE", path / "short"))
            short.prepare(inputs)
        start = time.perf_counter()
        params = weights.load(args.model, path, args.workers, source)
        seconds = time.perf_counter() - start
        return int(bool(evaluate(args.model, path, params, args.output, inputs, seconds)))


if __name__ == "__main__":
    sys.exit(main())
