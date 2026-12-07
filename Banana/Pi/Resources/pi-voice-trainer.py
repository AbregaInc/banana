import argparse
import json
import math
import os
from pathlib import Path
import random
import re
import signal
import sys
import threading
import time
from typing import Any, Callable, Dict, Iterable, List, Optional, Sequence, Tuple


DEFAULT_SYSTEM_PROMPT = (
    "Write the first-person email reply as the user named in the prompt, "
    "matching their natural tone, brevity, capitalization, and sign-off style. "
    "Never output email header lines (Subject:, From:, To:), meta preamble, or bracketed placeholders ([Insert ...]). "
    "When opening with a greeting to a named person, address the recipient by first name (never address the owner's own name and never write bare 'Hi.' or 'Hi,'). "
    "Output only the reply text with no preamble."
)

TOOL_SYSTEM_PROMPT = (
    "Decide the next action for the email thread. Respond with a single valid JSON object only, "
    'using schema {"tool": "<name>", "args": {...}} where tool is one of '
    "check_time, find_free_time, read_thread, ask_owner, no_reply_needed, submit_reply."
)

ALLOWED_TOOLS = frozenset({
    "check_time",
    "find_free_time",
    "read_thread",
    "ask_owner",
    "no_reply_needed",
    "submit_reply",
})

PREFERRED_LORA_KEYS = (
    "self_attn.q_proj",
    "self_attn.k_proj",
    "self_attn.v_proj",
    "self_attn.o_proj",
    "mlp.gate_proj",
    "mlp.up_proj",
    "mlp.down_proj",
)

TOOL_REPLAY_EXAMPLES: Tuple[Tuple[str, Dict[str, Any]], ...] = (
    (
        "Account: noor@plan.example\nFrom: sam@plan.example\nSubject: Tuesday lunch?\nBody: Are you free around 12:30pm Tuesday near the office?",
        {"tool": "check_time", "args": {"day": "tuesday", "start": "12:30"}},
    ),
    (
        "Account: noor@plan.example\nFrom: alex@northwind.example\nSubject: Quote approval\nBody: Can you sign off on the $1,400 hardware spend before 4pm?",
        {"tool": "ask_owner", "args": {"question": "Approve $1,400 hardware spend for northwind.example?"}},
    ),
    (
        "Account: noor@plan.example\nFrom: billing@stripe.example\nSubject: Receipt #9921\nBody: Your automated monthly receipt is attached for your records.",
        {"tool": "no_reply_needed", "args": {"reason": "automated_receipt"}},
    ),
    (
        "Account: noor@plan.example\nFrom: lee@plan.example\nSubject: PR #412\nBody: Per our earlier thread, which option did we pick?",
        {"tool": "read_thread", "args": {"scope": "recent_messages"}},
    ),
    (
        "Account: noor@plan.example\nFrom: dana@meadow.example\nSubject: Handouts\nBody: Can you send 16:9 slides? Owner note: send pdf link https://deck.meadow.example/v2",
        {"tool": "submit_reply", "args": {"body": "sending 16:9 pdf here: https://deck.meadow.example/v2"}},
    ),
    (
        "Account: noor@plan.example\nFrom: kai@orbit.example\nSubject: Friday deploy window\nBody: Does 3pm Friday work for our joint cutover?",
        {"tool": "check_time", "args": {"day": "friday", "start": "15:00"}},
    ),
    (
        "Account: noor@plan.example\nFrom: alerts@github.example\nSubject: [CI] Nightly passed\nBody: Workflow completed in 4m12s with 0 failures.",
        {"tool": "no_reply_needed", "args": {"reason": "ci_notification"}},
    ),
    (
        "Account: noor@plan.example\nFrom: pat@harbor.example\nSubject: Budget cap\nBody: Should we raise the contractor cap to $8,500/mo?",
        {"tool": "ask_owner", "args": {"question": "Raise contractor cap for harbor.example to $8,500/mo?"}},
    ),
    (
        "Account: noor@plan.example\nFrom: sam@plan.example\nSubject: Re: API keys\nBody: Thanks, got it — closing the ticket!",
        {"tool": "no_reply_needed", "args": {"reason": "already_closed"}},
    ),
    (
        "Account: noor@plan.example\nFrom: alex@northwind.example\nSubject: Previous vendor terms\nBody: Did we agree on net-30 or net-45 earlier in this email chain?",
        {"tool": "read_thread", "args": {"scope": "earlier_terms"}},
    ),
    (
        "Account: noor@plan.example\nFrom: lee@plan.example\nSubject: Release cutoff\nBody: Owner already approved holding beta until 9am Monday.",
        {"tool": "submit_reply", "args": {"body": "let's hold beta until 9am monday."}},
    ),
    (
        "Account: noor@plan.example\nFrom: dana@meadow.example\nSubject: Reschedule coffee\nBody: What open times do you have next Wednesday morning?",
        {"tool": "find_free_time", "args": {"date": "wednesday", "after": "08:00", "before": "12:00"}},
    ),
)

VALIDATION_TOOL_PROMPT = (
    "Account: noor@plan.example\nFrom: sam@plan.example\nSubject: Wednesday demo\n"
    "Body: Can you make a 30-minute slot at 2pm Wednesday?"
)

VALIDATION_REPLY_PROMPT = (
    "You are writing an email reply as Noor replying to Sam Lee <sam@plan.example>.\n"
    "Write strictly in first person as Noor; never address Noor or adopt Sam Lee <sam@plan.example>'s role or signature.\n"
    "If you use a greeting, address Sam (e.g. \"Hi Sam,\").\n"
    "Subject: Re: Friday standup\n\n"
    "Thread:\nSam Lee <sam@plan.example>:\nThanks for sharing the updated timeline, looks clear on our end!\n\n"
    "Write Noor's natural reply based strictly on the thread above without inventing private facts or unstated commitments."
)

_THOUGHT_BLOCK_RE = re.compile(
    r"(?:<\|channel>thought[\s\S]*?<channel\|>|<think>[\s\S]*?</think>)",
    re.IGNORECASE,
)
_FORBIDDEN_REPLY_PATTERNS = (
    "write the first-person email reply",
    "your rough note:",
    "subject:",
    "from:",
    "[insert",
)


def start_parent_watchdog(parent_pid: int) -> None:
    if parent_pid <= 1:
        return

    def watch() -> None:
        wait = threading.Event()
        while not wait.wait(1.0):
            if os.getppid() != parent_pid:
                os.kill(os.getpid(), signal.SIGTERM)
                wait.wait(2.0)
                os._exit(1)

    threading.Thread(target=watch, daemon=True).start()


def build_tool_replay_records() -> List[Dict[str, Any]]:
    return [
        {
            "system": TOOL_SYSTEM_PROMPT,
            "prompt": prompt,
            "completion": json.dumps(call, separators=(",", ":"), sort_keys=True),
            "weight": 1.0,
            "register": "tool",
        }
        for prompt, call in TOOL_REPLAY_EXAMPLES
    ]


def load_sft_records(path: Path) -> List[Dict[str, Any]]:
    records: List[Dict[str, Any]] = []
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line:
            continue
        obj = json.loads(line)
        prompt = str(obj.get("prompt") or "").strip()
        completion = str(obj.get("completion") or "").strip()
        if not prompt or not completion:
            continue
        system = str(obj.get("system") or DEFAULT_SYSTEM_PROMPT).strip() or DEFAULT_SYSTEM_PROMPT
        weight = float(obj.get("weight", 1.0))
        if not math.isfinite(weight) or weight <= 0.0:
            weight = 1.0
        records.append(
            {
                "system": system,
                "prompt": prompt,
                "completion": completion,
                "weight": weight,
                "register": str(obj.get("register") or "external"),
            }
        )
    return records


def resolve_lora_keys(model: Any, requested_keys: Optional[str] = None) -> Optional[List[str]]:
    if requested_keys is not None and requested_keys.strip():
        parsed = [
            k.strip()
            for k in requested_keys.split(",")
            if k.strip() and "experts" not in k and "router" not in k
        ]
        return parsed or None
    layers = getattr(model, "layers", [])
    if not layers:
        return None
    if not any(hasattr(layer, "experts") for layer in layers):
        return None
    last_modules = {k for k, _ in layers[-1].named_modules() if k}
    resolved = [k for k in PREFERRED_LORA_KEYS if k in last_modules]
    return resolved or None


def build_adapter_config(
    num_layers: int,
    rank: int,
    scale: float,
    dropout: float = 0.0,
    lora_keys: Optional[Sequence[str]] = None,
) -> Dict[str, Any]:
    lora_params: Dict[str, Any] = {
        "rank": int(rank),
        "scale": float(scale),
        "dropout": float(dropout),
    }
    if lora_keys is not None:
        lora_params["keys"] = [str(k) for k in lora_keys]
    return {
        "fine_tune_type": "lora",
        "num_layers": int(num_layers),
        "lora_parameters": lora_params,
    }


def _atomic_write_text(path: Path, text: str) -> None:
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    tmp.write_text(text, encoding="utf-8")
    os.replace(tmp, path)


def _iter_numeric_values(value: Any) -> Iterable[float]:
    if hasattr(value, "tolist"):
        value = value.tolist()
    if isinstance(value, (list, tuple)):
        for item in value:
            yield from _iter_numeric_values(item)
    else:
        yield float(value)


def check_adapter_weights_finite(weights: Dict[str, Any], mx_mod: Any = None) -> Tuple[bool, str]:
    if not weights:
        return False, "empty_adapter_weights"
    for name, tensor in weights.items():
        if "experts" in name or "router" in name:
            return False, f"forbidden_module:{name}"
        if mx_mod is not None and isinstance(tensor, getattr(mx_mod, "array", ())):
            if tensor.size <= 0:
                return False, f"empty_tensor:{name}"
            if not bool(mx_mod.all(mx_mod.isfinite(tensor))):
                return False, f"non_finite_tensor:{name}"
        else:
            count = 0
            for val in _iter_numeric_values(tensor):
                count += 1
                if not math.isfinite(val):
                    return False, f"non_finite_tensor:{name}"
            if count == 0:
                return False, f"empty_tensor:{name}"
    return True, "ok"


def parse_tool_json(text: str) -> Optional[Dict[str, Any]]:
    cleaned = _THOUGHT_BLOCK_RE.sub("", text or "").strip()
    if cleaned.startswith("```"):
        lines = [line for line in cleaned.splitlines() if not line.strip().startswith("```")]
        cleaned = "\n".join(lines).strip()
    try:
        obj = json.loads(cleaned)
    except json.JSONDecodeError:
        start = cleaned.find("{")
        end = cleaned.rfind("}")
        if start < 0 or end <= start:
            return None
        try:
            obj = json.loads(cleaned[start : end + 1])
        except json.JSONDecodeError:
            return None
    if not isinstance(obj, dict):
        return None
    tool = obj.get("tool")
    args = obj.get("args")
    if not isinstance(tool, str) or tool not in ALLOWED_TOOLS or not isinstance(args, dict):
        return None
    return obj


def evaluate_validation_results(
    weights_ok: bool,
    weights_reason: str,
    tool_output: str,
    reply_output: str,
) -> Dict[str, Any]:
    reasons: List[str] = []
    if not weights_ok:
        reasons.append(weights_reason)
    parsed_tool = parse_tool_json(tool_output)
    if parsed_tool is None:
        reasons.append("invalid_tool_json")
    cleaned_reply = _THOUGHT_BLOCK_RE.sub("", reply_output or "").strip()
    if not cleaned_reply or len(cleaned_reply) > 2000:
        reasons.append("invalid_reply_length")
    lowered = cleaned_reply.lower()
    if any(marker in lowered for marker in _FORBIDDEN_REPLY_PATTERNS):
        reasons.append("reply_prompt_or_header_leak")
    return {
        "passed": len(reasons) == 0,
        "reasons": reasons,
        "weights_ok": bool(weights_ok),
        "tool_name": parsed_tool["tool"] if parsed_tool else None,
        "reply_chars": len(cleaned_reply),
    }


def format_chat_prompt(tokenizer: Any, system: str, user: str) -> str:
    messages: List[Dict[str, str]] = []
    if system:
        messages.append({"role": "system", "content": system})
    messages.append({"role": "user", "content": user})
    try:
        return tokenizer.apply_chat_template(
            messages,
            tokenize=False,
            add_generation_prompt=True,
            enable_thinking=False,
        )
    except TypeError:
        return tokenizer.apply_chat_template(
            messages,
            tokenize=False,
            add_generation_prompt=True,
        )


def encode_pair(
    tokenizer: Any,
    system: str,
    prompt: str,
    completion: str,
    max_seq_len: int,
    mx_mod: Any,
) -> Optional[Tuple[Any, int]]:
    prompt_text = format_chat_prompt(tokenizer, system, prompt)
    prompt_ids = tokenizer.encode(prompt_text, add_special_tokens=False)
    eos = tokenizer.eos_token or ""
    comp_ids = tokenizer.encode(completion + eos, add_special_tokens=False)
    if not comp_ids or not prompt_ids:
        return None
    if len(prompt_ids) + len(comp_ids) > max_seq_len:
        keep_prompt = max(16, max_seq_len - len(comp_ids))
        prompt_ids = prompt_ids[-keep_prompt:]
        max_comp = max(1, max_seq_len - len(prompt_ids))
        comp_ids = comp_ids[:max_comp]
    tokens = mx_mod.array([prompt_ids + comp_ids], dtype=mx_mod.int32)
    return tokens, len(prompt_ids)


def set_lora_training_mode(model: Any, num_layers: int, training: bool) -> None:
    model.eval()
    if training and hasattr(model, "layers"):
        first_lora = max(0, len(model.layers) - num_layers)
        for layer in model.layers[first_lora:]:
            layer.train()


def enable_safe_grad_checkpoint(model: Any, mx_mod: Any) -> List[Tuple[type, Callable[..., Any]]]:
    patched: List[Tuple[type, Callable[..., Any]]] = []
    seen_types = set()
    for layer in getattr(model, "layers", []):
        layer_type = type(layer)
        if layer_type in seen_types:
            continue
        seen_types.add(layer_type)
        orig_call = layer_type.__call__

        def make_wrapped(fn: Callable[..., Any]) -> Callable[..., Any]:
            def checkpointed_fn(self: Any, *args: Any, **kwargs: Any) -> Any:
                if not getattr(self, "training", False):
                    return fn(self, *args, **kwargs)

                def inner_fn(params: Any, *inner_args: Any, **inner_kwargs: Any) -> Any:
                    self.update(params)
                    return fn(self, *inner_args, **inner_kwargs)

                return mx_mod.checkpoint(inner_fn)(self.trainable_parameters(), *args, **kwargs)

            return checkpointed_fn

        layer_type.__call__ = make_wrapped(orig_call)
        patched.append((layer_type, orig_call))
    return patched


def restore_grad_checkpoint(patched: List[Tuple[type, Callable[..., Any]]]) -> None:
    for layer_type, orig_call in patched:
        layer_type.__call__ = orig_call


def train_and_validate(args: argparse.Namespace) -> int:
    import mlx.core as mx
    import mlx.nn as nn
    import mlx.optimizers as optim
    from mlx.utils import tree_flatten, tree_map
    import mlx_lm
    from mlx_lm.sample_utils import make_sampler
    from mlx_lm.tuner.utils import linear_to_lora_layers

    rng = random.Random(args.seed)
    mx.random.seed(args.seed)
    mx.reset_peak_memory()

    model, tokenizer = mlx_lm.load(args.model)
    patched_ckpt: List[Tuple[type, Callable[..., Any]]] = []
    try:
        model.freeze()
        lora_keys = resolve_lora_keys(model, args.lora_keys)
        lora_params: Dict[str, Any] = {"rank": args.rank, "scale": args.scale, "dropout": 0.0}
        if lora_keys is not None:
            lora_params["keys"] = lora_keys
        linear_to_lora_layers(model, args.num_layers, lora_params)
        if args.grad_checkpoint:
            patched_ckpt = enable_safe_grad_checkpoint(model, mx)

        records = load_sft_records(args.sft_data) + build_tool_replay_records()
        encoded: List[Tuple[Any, int, float]] = []
        for rec in records:
            pair = encode_pair(tokenizer, rec["system"], rec["prompt"], rec["completion"], args.max_seq_len, mx)
            if pair is not None:
                tokens, prompt_len = pair
                encoded.append((tokens, prompt_len, rec["weight"]))
        if not encoded:
            raise RuntimeError("No valid SFT examples encoded.")

        set_lora_training_mode(model, args.num_layers, training=True)
        total_updates = max(1, ((len(encoded) + args.sft_accum_steps - 1) // args.sft_accum_steps) * args.sft_epochs)
        lr_schedule = optim.cosine_decay(args.sft_lr, total_updates, end=args.sft_lr * 0.1)
        opt = optim.AdamW(learning_rate=lr_schedule, weight_decay=0.01)

        t0 = time.perf_counter()
        step_losses: List[float] = []
        for _epoch in range(args.sft_epochs):
            indices = list(range(len(encoded)))
            rng.shuffle(indices)
            for start in range(0, len(indices), args.sft_accum_steps):
                batch_ids = indices[start : start + args.sft_accum_steps]
                accum_grads = None
                weight_sum = 0.0
                batch_loss_sum = 0.0
                for idx in batch_ids:
                    tokens, prompt_len, weight = encoded[idx]

                    def loss_fn(m: Any) -> Any:
                        logits = m(tokens[:, :-1]).astype(mx.float32)
                        comp_logits = logits[:, prompt_len - 1 :, :]
                        comp_targets = tokens[:, prompt_len:]
                        per_tok_nll = nn.losses.cross_entropy(comp_logits, comp_targets, reduction="none")
                        return mx.mean(per_tok_nll) * weight

                    val, grads = nn.value_and_grad(model, loss_fn)(model)
                    mx.eval(val, grads)
                    loss_scalar = float(val)
                    if not math.isfinite(loss_scalar):
                        raise RuntimeError(f"Non-finite SFT loss: {loss_scalar}")
                    batch_loss_sum += loss_scalar
                    weight_sum += weight
                    accum_grads = grads if accum_grads is None else tree_map(lambda a, g: a + g, accum_grads, grads)
                    mx.eval(accum_grads)

                denom = max(1e-6, weight_sum)
                averaged = tree_map(lambda g: g / denom, accum_grads)
                sq_norm = mx.array(0.0, dtype=mx.float32)
                for _, g in tree_flatten(averaged):
                    sq_norm = sq_norm + mx.sum(g.astype(mx.float32) * g.astype(mx.float32))
                grad_norm = float(mx.sqrt(sq_norm))
                if not math.isfinite(grad_norm):
                    raise RuntimeError(f"Non-finite SFT grad norm: {grad_norm}")
                clip_scale = min(1.0, 1.0 / (grad_norm + 1e-6))
                clipped = tree_map(lambda g: (g * clip_scale).astype(g.dtype), averaged)
                opt.update(model, clipped)
                mx.eval(model.trainable_parameters(), opt.state)
                step_losses.append(round(batch_loss_sum / denom, 5))

        args.output_dir.mkdir(parents=True, exist_ok=True)
        weights = dict(tree_flatten(model.trainable_parameters()))
        weights_ok, weights_reason = check_adapter_weights_finite(weights, mx_mod=mx)
        tmp_weights = args.output_dir / f".adapters.{os.getpid()}.safetensors"
        mx.save_safetensors(str(tmp_weights), weights)
        os.replace(tmp_weights, args.output_dir / "adapters.safetensors")

        cfg = build_adapter_config(
            num_layers=args.num_layers,
            rank=args.rank,
            scale=args.scale,
            dropout=0.0,
            lora_keys=lora_keys,
        )
        _atomic_write_text(
            args.output_dir / "adapter_config.json",
            json.dumps(cfg, indent=2, sort_keys=True) + "\n",
        )

        set_lora_training_mode(model, args.num_layers, training=False)
        sampler = make_sampler(temp=0.0)
        tool_prompt = format_chat_prompt(tokenizer, TOOL_SYSTEM_PROMPT, VALIDATION_TOOL_PROMPT)
        tool_out = mlx_lm.generate(model, tokenizer, prompt=tool_prompt, max_tokens=96, sampler=sampler, verbose=False)
        reply_prompt = format_chat_prompt(tokenizer, DEFAULT_SYSTEM_PROMPT, VALIDATION_REPLY_PROMPT)
        reply_out = mlx_lm.generate(model, tokenizer, prompt=reply_prompt, max_tokens=96, sampler=sampler, verbose=False)

        validation = evaluate_validation_results(weights_ok, weights_reason, tool_out, reply_out)
        metrics = {
            "wall_seconds": round(time.perf_counter() - t0, 3),
            "peak_gpu_gb": round(mx.get_peak_memory() / 1e9, 3),
            "sft_examples": len(encoded),
            "steps": len(step_losses),
            "initial_loss": step_losses[0] if step_losses else 0.0,
            "final_loss": step_losses[-1] if step_losses else 0.0,
            "lora_keys": lora_keys,
            "validation": validation,
        }
        _atomic_write_text(
            args.output_dir / "validation.json",
            json.dumps(validation, indent=2, sort_keys=True) + "\n",
        )
        _atomic_write_text(
            args.output_dir / "metrics.json",
            json.dumps(metrics, indent=2, sort_keys=True) + "\n",
        )
        print(json.dumps(metrics, indent=2, sort_keys=True))
        return 0 if validation["passed"] else 2
    finally:
        restore_grad_checkpoint(patched_ckpt)


def main() -> None:
    parser = argparse.ArgumentParser(description="On-device SFT Voice LoRA trainer.")
    parser.add_argument("--parent-pid", type=int, default=0)
    parser.add_argument("--model", required=True)
    parser.add_argument("--sft-data", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--num-layers", type=int, default=8)
    parser.add_argument("--rank", type=int, default=8)
    parser.add_argument("--scale", type=float, default=2.0)
    parser.add_argument("--lora-keys", default=None)
    parser.add_argument("--sft-epochs", type=int, default=2)
    parser.add_argument("--sft-lr", type=float, default=1.5e-4)
    parser.add_argument("--sft-accum-steps", type=int, default=4)
    parser.add_argument("--max-seq-len", type=int, default=384)
    parser.add_argument("--grad-checkpoint", action="store_true")
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args()

    start_parent_watchdog(args.parent_pid)
    sys.exit(train_and_validate(args))


if __name__ == "__main__":
    main()
