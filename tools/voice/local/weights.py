import hashlib
import json
import math
from concurrent.futures import ThreadPoolExecutor
from collections import deque
from pathlib import Path
import subprocess
import time

import numpy as np

MANIFEST = json.loads(Path(__file__).with_name("models.json").read_text())
MODELS = {k: (spec["repo"], spec["revision"]) for k, spec in MANIFEST.items()}
PART = 32 * 1024**2


def get(url, span=None):
    limit = max(span[1] - span[0], 65536) if span else 64 * 1024**2
    options = ["--range", f"{span[0]}-{span[1] - 1}"] if span else []
    data = subprocess.check_output(["curl", "--disable", "--proto", "=https", "--fail", "--silent",
                                    "--show-error", "--location", "--retry", "4", "--max-filesize", str(limit),
                                    "--connect-timeout", "15", "--max-time", "150", *options, url])
    if span and len(data) != span[1] - span[0]:
        raise ValueError(f"Truncated transfer for range {span}")
    return data


def prepare(key, folder, source=None):
    spec = MANIFEST[key]
    base = f"https://huggingface.co/{spec['repo']}/resolve/{spec['revision']}/"
    folder.mkdir(parents=True, exist_ok=True)
    for name, expected in spec["metadata"].items():
        path = folder / name
        origin = source / name if source else path
        data = origin.read_bytes() if source or origin.exists() else get(base + name)
        if hashlib.sha256(data).hexdigest() != expected:
            raise ValueError(f"Unexpected contents of {name}")
        if origin != path or not path.exists():
            path.write_bytes(data)
    mapping = json.loads((folder / "model.safetensors.index.json").read_text())["weight_map"]
    if set(mapping.values()) != spec["shards"].keys():
        raise ValueError("Shard list disagrees with pinned release")
    return [(source / name if source else base + name, info, {k for k, v in mapping.items() if v == name})
            for name, info in sorted(spec["shards"].items())]


def blocks(url, size, workers):
    if not 1 <= workers <= 12:
        raise ValueError("Expected 1 to 12 download workers")
    if isinstance(url, Path):
        if url.stat().st_size != size:
            raise ValueError("Unexpected local shard size")
        with url.open("rb") as stream:
            yield from iter(lambda: stream.read(PART), b"")
        return
    with ThreadPoolExecutor(workers) as executor:
        pending = deque()
        for offset in range(0, size, PART):
            pending.append(executor.submit(get, url, (offset, min(offset + PART, size))))
            if len(pending) == workers:
                yield pending.popleft().result()
        while pending:
            yield pending.popleft().result()


class Reader:
    def __init__(self, parts):
        self.parts = iter(parts)
        self.digest = hashlib.sha256()
        self.buffer = memoryview(b"")
        self.pos = 0

    def read(self, size):
        data = bytearray(size)
        view = memoryview(data)
        while view:
            if not self.buffer:
                self.buffer = memoryview(next(self.parts, b""))
                if not self.buffer:
                    raise ValueError("Truncated weights")
                self.digest.update(self.buffer)
            n = min(len(view), len(self.buffer))
            view[:n] = self.buffer[:n]
            self.buffer = self.buffer[n:]
            view = view[n:]
            self.pos += n
        return data


def decode(parts, info, names, convert):
    reader = Reader(parts)
    length = int.from_bytes(reader.read(8), "little")
    if length > min(info["size"] - 8, 16 * 1024**2):
        raise ValueError("Invalid safetensors header")
    header = json.loads(reader.read(length))
    header.pop("__metadata__", None)
    if header.keys() != names:
        raise ValueError("Unexpected weight index")
    weights = {}
    for key in sorted(header, key=lambda k: header[k]["data_offsets"][0]):
        record = header[key]
        start, end = record["data_offsets"]
        dtype = record["dtype"]
        storage = np.dtype({"BF16": "<u2", "F16": "<f2", "F32": "<f4", "U32": "<u4"}[dtype])
        shape = record["shape"]
        if (start != reader.pos - length - 8 or end - start != math.prod(shape) * storage.itemsize
                or not 0 < end - start <= 1536 * 1024**2 or end > info["size"] - length - 8):
            raise ValueError(f"Unexpected tensor layout at {key}")
        array = np.frombuffer(reader.read(end - start), dtype=storage).reshape(shape)
        weights[key] = convert(array, dtype)
        del array
    if reader.pos != info["size"] or reader.digest.hexdigest() != info["sha256"]:
        raise ValueError("Shard checksum mismatch")
    return weights


def load(key, folder, workers=8, source=None):
    import mlx.core as mx
    mx.set_cache_limit(128 * 1024**2)

    def convert(array, dtype):
        value = mx.array(array)
        return value.view(mx.bfloat16) if dtype == "BF16" else value

    result = {}
    shards = prepare(key, folder, source)
    for i, (url, info, names) in enumerate(shards, 1):
        start = time.monotonic()
        result.update(decode(blocks(url, info["size"], workers), info, names, convert))
        print(f"{key} verified shard {i}/{len(shards)} in {time.monotonic()-start:.1f}s, "
              f"{mx.get_active_memory()/1e9:.2f} GB loaded", flush=True)
    return result
