from dataclasses import dataclass
import json
import math
from pathlib import Path
from typing import Dict, List, Optional, Sequence


@dataclass(frozen=True)
class SFTRecord:
    prompt: str
    completion: str
    weight: float
    register: str
    created_at_millis: int


@dataclass(frozen=True)
class KTORecord:
    prompt: str
    completion: str
    desirable: bool
    weight: float
    source: str
    register: str
    created_at_millis: int


def sigmoid(x: float) -> float:
    if x >= 0:
        z = math.exp(-x)
        return 1.0 / (1.0 + z)
    z = math.exp(x)
    return z / (1.0 + z)


def compute_z0(kl_diffs: Sequence[float]) -> float:
    if not kl_diffs:
        return 0.0
    return max(0.0, sum(kl_diffs) / float(len(kl_diffs)))


def kto_loss_scalar(
    delta: float,
    z0: float,
    desirable: bool,
    beta: float = 0.1,
    lambda_d: float = 1.0,
    lambda_u: float = 1.0,
) -> float:
    clamped_delta = max(-30.0, min(30.0, delta))
    if desirable:
        return lambda_d * (1.0 - sigmoid(beta * (clamped_delta - z0)))
    return lambda_u * (1.0 - sigmoid(beta * (z0 - clamped_delta)))


def load_jsonl_dicts(path: Path) -> List[Dict]:
    items: List[Dict] = []
    for line in path.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        items.append(json.loads(stripped))
    return items


def parse_sft_record(obj: Dict) -> SFTRecord:
    return SFTRecord(
        prompt=str(obj["prompt"]),
        completion=str(obj["completion"]),
        weight=float(obj.get("weight", 1.0)),
        register=str(obj.get("register", "external")),
        created_at_millis=int(obj.get("createdAtMillis", 0)),
    )


def parse_kto_record(obj: Dict) -> KTORecord:
    prompt_val = obj.get("prompt")
    if prompt_val is None:
        prompt_val = obj["inboundPrompt"]
    return KTORecord(
        prompt=str(prompt_val),
        completion=str(obj["completion"]),
        desirable=bool(obj["desirable"]),
        weight=float(obj.get("weight", 1.0)),
        source=str(obj.get("source", "unknown")),
        register=str(obj.get("register", "external")),
        created_at_millis=int(obj.get("createdAtMillis", 0)),
    )


def load_sft_records(path: Path) -> List[SFTRecord]:
    return [parse_sft_record(obj) for obj in load_jsonl_dicts(path)]


def load_kto_records(path: Path) -> List[KTORecord]:
    return [parse_kto_record(obj) for obj in load_jsonl_dicts(path)]


def write_jsonl(path: Path, records: Sequence[Dict]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    lines = [json.dumps(record, sort_keys=True) for record in records]
    path.write_text("\n".join(lines) + ("\n" if lines else ""), encoding="utf-8")


def validate_kto_record(obj: Dict) -> Optional[str]:
    if not isinstance(obj, dict):
        return "record must be an object"
    for key in ("prompt", "completion", "desirable"):
        if key not in obj:
            return f"missing required field: {key}"
    if not isinstance(obj["prompt"], str) or not obj["prompt"].strip():
        return "prompt must be non-empty string"
    if not isinstance(obj["completion"], str) or not obj["completion"].strip():
        return "completion must be non-empty string"
    if not isinstance(obj["desirable"], bool):
        return "desirable must be boolean"
    return None
