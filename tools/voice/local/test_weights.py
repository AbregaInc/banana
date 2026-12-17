from hashlib import sha256
import json
from tempfile import TemporaryDirectory
from pathlib import Path
import unittest
from unittest.mock import patch

if __package__:
    from . import weights
else:
    import weights


def fake_shard(start=0, shape=None):
    header = {"w": {"dtype": "U32", "shape": shape or [2], "data_offsets": [start, 8]},
              "a": {"dtype": "BF16", "shape": [1], "data_offsets": [8, 10]}, "__metadata__": {}}
    data = json.dumps(header).encode()
    payload = len(data).to_bytes(8, "little") + data + bytes([1, 0, 0, 0, 2, 0, 0, 0, 128, 63])
    return payload, {"size": len(payload), "sha256": sha256(payload).hexdigest()}


def decode(parts, info, names=frozenset(("w", "a"))):
    return weights.decode(parts, info, names, lambda array, dtype: (array.tolist(), dtype))


class TransferTest(unittest.TestCase):
    def test_parallel_ranges_keep_order_and_handle_final_partial_block(self):
        data, info = fake_shard()
        for size in (1, 4, 37, 127, 200):
            with patch.object(weights, "PART", size), patch.object(weights, "get", lambda url, s: data[s[0]:s[1]]):
                result = decode(weights.blocks("test", len(data), 3), info)
                self.assertEqual(result, {"w": ([1, 2], "U32"), "a": ([16256], "BF16")})

    def test_checksum_index_truncation_offset_shape_and_header_guards(self):
        data, info = fake_shard()
        for parts in ([data[:-1]], [data[:-1] + b"x"], [bytes([255] * 8)], []):
            with self.assertRaises(ValueError):
                decode(parts, info)
        with self.assertRaisesRegex(ValueError, "index"):
            decode([data], info, {"w"})
        for malformed, metadata in (fake_shard(start=1), fake_shard(shape=[1])):
            with self.assertRaisesRegex(ValueError, "layout"):
                decode([malformed], metadata)

    def test_local_source_pins_metadata_and_shard_without_network_fallback(self):
        data, info = fake_shard()
        index = "model.safetensors.index.json"
        mapping = json.dumps({"weight_map": {"a": "part", "w": "part"}}).encode()
        spec = {"repo": "test", "revision": "test", "metadata": {index: sha256(mapping).hexdigest()},
                "shards": {"part": info}}
        with TemporaryDirectory() as directory, patch.dict(weights.MANIFEST, {"test": spec}), \
                patch.object(weights, "get") as network:
            source = Path(directory)
            target = source / "work"
            with self.assertRaises(FileNotFoundError):
                weights.prepare("test", target, source)
            (source / index).write_bytes(mapping)
            (source / "part").write_bytes(data)
            [(path, record, keys)] = weights.prepare("test", target, source)
            self.assertEqual((target / index).read_bytes(), mapping)
            result = decode(weights.blocks(path, len(data), 1), record, keys)
            self.assertEqual(result["w"], ([1, 2], "U32"))
            with self.assertRaisesRegex(ValueError, "size"):
                list(weights.blocks(path, 2, 1))
            (source / index).write_bytes(b"{}")
            with self.assertRaisesRegex(ValueError, "contents"):
                weights.prepare("test", target, source)
            network.assert_not_called()

    def test_reject_ignored_ranges_and_invalid_concurrency(self):
        with patch.object(weights.subprocess, "check_output", return_value=b"0123"):
            with self.assertRaises(ValueError):
                weights.get("test", (1, 3))
        for n in (0, 13):
            with self.assertRaises(ValueError):
                list(weights.blocks("test", 4, n))
