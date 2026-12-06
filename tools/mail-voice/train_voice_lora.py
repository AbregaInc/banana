import argparse
import json
import math
from pathlib import Path
import random
import sys
import time
from typing import Callable, Dict, List, Optional, Sequence, Tuple

import mlx.core as mx
import mlx.nn as nn
import mlx.optimizers as optim
from mlx.utils import tree_flatten, tree_map
import mlx_lm
from mlx_lm.models import base as mlx_base
from mlx_lm.tuner.utils import linear_to_lora_layers

from kto_math import KTORecord, SFTRecord, compute_z0, load_kto_records, load_sft_records


DEFAULT_SYSTEM_PROMPT = (
    "Write the owner's email reply matching the owner's natural tone and length. "
    "Answer directly using only facts present in the incoming email or intent note. "
    "Output only the reply text with no preamble."
)


def format_chat_prompt(tokenizer, system: str, user: str) -> str:
    messages = []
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
    tokenizer,
    system: str,
    prompt: str,
    completion: str,
    max_seq_len: int,
) -> Optional[Tuple[mx.array, int]]:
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
    tokens = mx.array([prompt_ids + comp_ids], dtype=mx.int32)
    return tokens, len(prompt_ids)


def load_raw_systems_by_prompt(path: Path) -> Dict[str, str]:
    systems: Dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        obj = json.loads(stripped)
        if "prompt" in obj and "system" in obj:
            systems[str(obj["prompt"])] = str(obj["system"])
    return systems


def make_pure_mlx_sdpa(orig_fn: Callable):
    def pure_mlx_sdpa(queries, keys, values, cache, scale, mask, sinks=None):
        if cache is not None:
            return orig_fn(queries, keys, values, cache=cache, scale=scale, mask=mask, sinks=sinks)
        q_heads = queries.shape[1]
        kv_heads = keys.shape[1]
        if q_heads != kv_heads:
            repeat = q_heads // kv_heads
            keys = mx.repeat(keys, repeat, axis=1)
            values = mx.repeat(values, repeat, axis=1)
        scores = (
            queries.astype(mx.float32) @ keys.astype(mx.float32).transpose(0, 1, 3, 2)
        ) * scale
        if isinstance(mask, str) and mask == "causal":
            length = scores.shape[-1]
            causal = nn.MultiHeadAttention.create_additive_causal_mask(length, dtype=mx.float32)
            scores = scores + causal
        elif mask is not None:
            if mask.dtype == mx.bool_:
                scores = mx.where(mask, scores, mx.array(-1e9, dtype=mx.float32))
            else:
                scores = scores + mask.astype(mx.float32)
        weights = mx.softmax(scores, axis=-1)
        out = weights @ values.astype(mx.float32)
        return out.astype(queries.dtype)

    return pure_mlx_sdpa


def patch_attention_for_vjp(model) -> List[Tuple[object, Callable]]:
    patched: List[Tuple[object, Callable]] = []
    seen_modules = set()
    for layer in getattr(model, "layers", []):
        attn = getattr(layer, "self_attn", None)
        if attn is None:
            continue
        mod = sys.modules.get(type(attn).__module__)
        if mod is None or id(mod) in seen_modules:
            continue
        seen_modules.add(id(mod))
        orig = getattr(mod, "scaled_dot_product_attention", None)
        if orig is not None:
            setattr(mod, "scaled_dot_product_attention", make_pure_mlx_sdpa(orig))
            patched.append((mod, orig))
    if not patched and hasattr(mlx_base, "scaled_dot_product_attention"):
        orig = mlx_base.scaled_dot_product_attention
        mlx_base.scaled_dot_product_attention = make_pure_mlx_sdpa(orig)
        patched.append((mlx_base, orig))
    return patched


def restore_attention(patched: List[Tuple[object, Callable]]) -> None:
    for mod, orig in patched:
        setattr(mod, "scaled_dot_product_attention", orig)


def set_lora_training_mode(model, num_layers: int, training: bool) -> None:
    model.eval()
    if training and hasattr(model, "layers"):
        first_lora = max(0, len(model.layers) - num_layers)
        for layer in model.layers[first_lora:]:
            layer.train()


def enable_safe_grad_checkpoint(model) -> List[Tuple[type, Callable]]:
    patched: List[Tuple[type, Callable]] = []
    seen_types = set()
    for layer in getattr(model, "layers", []):
        layer_type = type(layer)
        if layer_type in seen_types:
            continue
        seen_types.add(layer_type)
        orig_call = layer_type.__call__

        def make_wrapped(fn: Callable):
            def checkpointed_fn(self, *args, **kwargs):
                if not getattr(self, "training", False):
                    return fn(self, *args, **kwargs)

                def inner_fn(params, *inner_args, **inner_kwargs):
                    self.update(params)
                    return fn(self, *inner_args, **inner_kwargs)

                return mx.checkpoint(inner_fn)(self.trainable_parameters(), *args, **kwargs)

            return checkpointed_fn

        layer_type.__call__ = make_wrapped(orig_call)
        patched.append((layer_type, orig_call))
    return patched


def restore_grad_checkpoint(patched: List[Tuple[type, Callable]]) -> None:
    for layer_type, orig_call in patched:
        layer_type.__call__ = orig_call


def sequence_nll_and_logp(model, tokens: mx.array, prompt_len: int) -> Tuple[mx.array, mx.array]:
    logits = model(tokens[:, :-1]).astype(mx.float32)
    comp_logits = logits[:, prompt_len - 1 :, :]
    comp_targets = tokens[:, prompt_len:]
    per_tok_nll = nn.losses.cross_entropy(comp_logits, comp_targets, reduction="none")
    mean_nll = mx.mean(per_tok_nll)
    sum_logp = -mx.sum(per_tok_nll)
    return mean_nll, sum_logp


def clip_gradients(grads, max_norm: float = 1.0):
    sq_norm = mx.array(0.0, dtype=mx.float32)
    for _, g in tree_flatten(grads):
        sq_norm = sq_norm + mx.sum(g.astype(mx.float32) * g.astype(mx.float32))
    norm = mx.sqrt(sq_norm)
    scale = mx.minimum(mx.array(1.0, dtype=mx.float32), max_norm / (norm + 1e-6))
    clipped = tree_map(lambda g: (g * scale).astype(g.dtype), grads)
    return clipped, float(norm)


def save_lora_adapter(
    model,
    adapter_dir: Path,
    num_layers: int,
    rank: int,
    scale: float,
    dropout: float = 0.0,
    lora_keys: Optional[Sequence[str]] = None,
) -> None:
    adapter_dir.mkdir(parents=True, exist_ok=True)
    weights = dict(tree_flatten(model.trainable_parameters()))
    mx.save_safetensors(str(adapter_dir / "adapters.safetensors"), weights)
    lora_params: Dict[str, object] = {
        "rank": int(rank),
        "scale": float(scale),
        "dropout": float(dropout),
    }
    if lora_keys is not None:
        lora_params["keys"] = list(lora_keys)
    config = {
        "fine_tune_type": "lora",
        "num_layers": int(num_layers),
        "lora_parameters": lora_params,
    }
    (adapter_dir / "adapter_config.json").write_text(
        json.dumps(config, indent=2, sort_keys=True),
        encoding="utf-8",
    )


def detect_model_type(model, model_path: str) -> str:
    cfg_path = Path(model_path) / "config.json"
    if cfg_path.exists():
        try:
            obj = json.loads(cfg_path.read_text(encoding="utf-8"))
            mt = str(obj.get("model_type") or "").strip()
            if mt:
                return mt
        except (OSError, json.JSONDecodeError):
            pass
    return str(getattr(getattr(model, "args", None), "model_type", "") or "").strip()


def resolve_lora_keys(model, requested_keys: Optional[str]) -> Optional[List[str]]:
    if requested_keys is not None and requested_keys.strip():
        parsed = [k.strip() for k in requested_keys.split(",") if k.strip()]
        return parsed or None
    layers = getattr(model, "layers", [])
    if not layers:
        return None
    if not any(hasattr(layer, "experts") for layer in layers):
        return None
    last_modules = {k for k, _ in layers[-1].named_modules() if k}
    preferred = (
        "self_attn.q_proj",
        "self_attn.k_proj",
        "self_attn.v_proj",
        "self_attn.o_proj",
        "mlp.gate_proj",
        "mlp.up_proj",
        "mlp.down_proj",
    )
    resolved = [k for k in preferred if k in last_modules]
    return resolved or None


def build_lr_schedule(base_lr: float, total_steps: int) -> optim.cosine_decay:
    return optim.cosine_decay(base_lr, max(1, total_steps), end=base_lr * 0.1)


def run_sft_stage(
    model,
    encoded_sft: List[Tuple[mx.array, int, float]],
    num_layers: int,
    epochs: int,
    lr: float,
    accum_steps: int,
    rng: random.Random,
) -> Dict:
    set_lora_training_mode(model, num_layers, training=True)
    total_updates = max(1, ((len(encoded_sft) + accum_steps - 1) // accum_steps) * epochs)
    opt = optim.AdamW(learning_rate=build_lr_schedule(lr, total_updates), weight_decay=0.01)

    t0 = time.perf_counter()
    step_losses: List[float] = []
    grad_norms: List[float] = []

    for _epoch in range(epochs):
        indices = list(range(len(encoded_sft)))
        rng.shuffle(indices)
        for start in range(0, len(indices), accum_steps):
            batch_ids = indices[start : start + accum_steps]
            accum_grads = None
            weight_sum = 0.0
            batch_loss_sum = 0.0

            for idx in batch_ids:
                tokens, prompt_len, weight = encoded_sft[idx]

                def loss_fn(m):
                    mean_nll, _ = sequence_nll_and_logp(m, tokens, prompt_len)
                    return mean_nll * weight

                val, grads = nn.value_and_grad(model, loss_fn)(model)
                mx.eval(val, grads)
                loss_scalar = float(val)
                if not math.isfinite(loss_scalar):
                    raise RuntimeError(f"Non-finite SFT loss: {loss_scalar}")
                batch_loss_sum += loss_scalar
                weight_sum += weight
                accum_grads = (
                    grads
                    if accum_grads is None
                    else tree_map(lambda a, g: a + g, accum_grads, grads)
                )
                mx.eval(accum_grads)

            denom = max(1e-6, weight_sum)
            averaged = tree_map(lambda g: g / denom, accum_grads)
            clipped, grad_norm = clip_gradients(averaged, max_norm=1.0)
            if not math.isfinite(grad_norm):
                raise RuntimeError(f"Non-finite SFT grad norm: {grad_norm}")
            opt.update(model, clipped)
            mx.eval(model.trainable_parameters(), opt.state)
            step_losses.append(round(batch_loss_sum / denom, 5))
            grad_norms.append(round(grad_norm, 5))

    elapsed = round(time.perf_counter() - t0, 3)
    return {
        "wall_seconds": elapsed,
        "steps": len(step_losses),
        "initial_loss": step_losses[0] if step_losses else 0.0,
        "final_loss": step_losses[-1] if step_losses else 0.0,
        "losses": step_losses,
        "max_grad_norm": max(grad_norms) if grad_norms else 0.0,
    }


def compute_reference_logprobs(
    model,
    encoded_kto: List[Tuple[mx.array, int, bool, float]],
    num_layers: int,
) -> Tuple[List[float], float]:
    set_lora_training_mode(model, num_layers, training=False)
    t0 = time.perf_counter()
    ref_logps: List[float] = []
    for tokens, prompt_len, _desirable, _weight in encoded_kto:
        _, sum_logp = sequence_nll_and_logp(model, tokens, prompt_len)
        mx.eval(sum_logp)
        val = float(sum_logp)
        if not math.isfinite(val):
            raise RuntimeError(f"Non-finite reference logprob: {val}")
        ref_logps.append(val)
    elapsed = round(time.perf_counter() - t0, 3)
    return ref_logps, elapsed


def run_kto_stage(
    model,
    encoded_kto: List[Tuple[mx.array, int, bool, float]],
    ref_logps: List[float],
    num_layers: int,
    epochs: int,
    lr: float,
    beta: float,
    batch_size: int,
    sft_anchor_weight: float,
    rng: random.Random,
) -> Dict:
    pos_count = sum(1 for item in encoded_kto if item[2])
    neg_count = max(1, len(encoded_kto) - pos_count)
    lambda_d = 1.0
    lambda_u = min(2.0, max(0.5, float(pos_count) / float(neg_count)))

    total_updates = max(1, ((len(encoded_kto) + batch_size - 1) // batch_size) * epochs)
    opt = optim.AdamW(learning_rate=build_lr_schedule(lr, total_updates), weight_decay=0.01)

    t0 = time.perf_counter()
    step_losses: List[float] = []
    z0_history: List[float] = []
    grad_norms: List[float] = []

    for _epoch in range(epochs):
        indices = list(range(len(encoded_kto)))
        rng.shuffle(indices)
        for start in range(0, len(indices), batch_size):
            batch_ids = indices[start : start + batch_size]

            set_lora_training_mode(model, num_layers, training=False)
            kl_diffs: List[float] = []
            for idx in batch_ids:
                tokens, prompt_len, _desirable, _weight = encoded_kto[idx]
                _, cur_logp = sequence_nll_and_logp(model, tokens, prompt_len)
                mx.eval(cur_logp)
                kl_diffs.append(float(cur_logp) - ref_logps[idx])
            z0 = compute_z0(kl_diffs)
            z0_history.append(round(z0, 5))

            set_lora_training_mode(model, num_layers, training=True)
            accum_grads = None
            weight_sum = 0.0
            batch_loss_sum = 0.0

            for idx in batch_ids:
                tokens, prompt_len, desirable, weight = encoded_kto[idx]
                ref_logp = ref_logps[idx]

                def loss_fn(m):
                    mean_nll, cur_logp = sequence_nll_and_logp(m, tokens, prompt_len)
                    delta = mx.clip(cur_logp - ref_logp, -30.0, 30.0)
                    if desirable:
                        pref = lambda_d * (1.0 - mx.sigmoid(beta * (delta - z0)))
                        item_loss = pref + sft_anchor_weight * mean_nll
                    else:
                        item_loss = lambda_u * (1.0 - mx.sigmoid(beta * (z0 - delta)))
                    return item_loss * weight

                val, grads = nn.value_and_grad(model, loss_fn)(model)
                mx.eval(val, grads)
                loss_scalar = float(val)
                if not math.isfinite(loss_scalar):
                    raise RuntimeError(f"Non-finite KTO loss: {loss_scalar}")
                batch_loss_sum += loss_scalar
                weight_sum += weight
                accum_grads = (
                    grads
                    if accum_grads is None
                    else tree_map(lambda a, g: a + g, accum_grads, grads)
                )
                mx.eval(accum_grads)

            denom = max(1e-6, weight_sum)
            averaged = tree_map(lambda g: g / denom, accum_grads)
            clipped, grad_norm = clip_gradients(averaged, max_norm=1.0)
            if not math.isfinite(grad_norm):
                raise RuntimeError(f"Non-finite KTO grad norm: {grad_norm}")
            opt.update(model, clipped)
            mx.eval(model.trainable_parameters(), opt.state)
            step_losses.append(round(batch_loss_sum / denom, 5))
            grad_norms.append(round(grad_norm, 5))

    elapsed = round(time.perf_counter() - t0, 3)
    return {
        "wall_seconds": elapsed,
        "steps": len(step_losses),
        "initial_loss": step_losses[0] if step_losses else 0.0,
        "final_loss": step_losses[-1] if step_losses else 0.0,
        "losses": step_losses,
        "z0_history": z0_history,
        "max_grad_norm": max(grad_norms) if grad_norms else 0.0,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Two-stage local MLX SFT -> cached-ref-logprob KTO Voice LoRA trainer.")
    parser.add_argument("--model", required=True)
    parser.add_argument("--sft-data", type=Path, required=True)
    parser.add_argument("--kto-data", type=Path, default=None)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--tool-replay", type=Path, default=None)
    parser.add_argument("--num-layers", type=int, default=8)
    parser.add_argument("--rank", type=int, default=16)
    parser.add_argument("--scale", type=float, default=2.0)
    parser.add_argument("--lora-keys", default=None)
    parser.add_argument("--skip-kto", action="store_true")
    parser.add_argument("--kto-max-examples", type=int, default=0)
    parser.add_argument("--sft-epochs", type=int, default=2)
    parser.add_argument("--kto-epochs", type=int, default=1)
    parser.add_argument("--sft-lr", type=float, default=1.5e-4)
    parser.add_argument("--kto-lr", type=float, default=5e-5)
    parser.add_argument("--kto-beta", type=float, default=0.1)
    parser.add_argument("--kto-batch-size", type=int, default=8)
    parser.add_argument("--sft-anchor-weight", type=float, default=0.1)
    parser.add_argument("--sft-accum-steps", type=int, default=4)
    parser.add_argument("--max-seq-len", type=int, default=384)
    parser.add_argument("--grad-checkpoint", action="store_true")
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args()

    if not args.skip_kto and args.kto_data is None:
        raise ValueError("--kto-data is required unless --skip-kto is set.")

    rng = random.Random(args.seed)
    mx.random.seed(args.seed)
    mx.reset_peak_memory()

    model, tokenizer = mlx_lm.load(args.model)
    model_type = detect_model_type(model, args.model)
    patched_attn = patch_attention_for_vjp(model) if "qwen3_5" in model_type.lower() else []
    patched_ckpt: List[Tuple[type, Callable]] = []
    try:
        model.freeze()
        lora_keys = resolve_lora_keys(model, args.lora_keys)
        lora_params: Dict[str, object] = {"rank": args.rank, "scale": args.scale, "dropout": 0.0}
        if lora_keys is not None:
            lora_params["keys"] = lora_keys
        linear_to_lora_layers(
            model,
            args.num_layers,
            lora_params,
        )
        if args.grad_checkpoint:
            patched_ckpt = enable_safe_grad_checkpoint(model)
        trainable_params = sum(v.size for _, v in tree_flatten(model.trainable_parameters()))
        total_params = sum(v.size for _, v in tree_flatten(model.parameters()))

        sft_records: List[SFTRecord] = load_sft_records(args.sft_data)
        sft_systems = load_raw_systems_by_prompt(args.sft_data)
        if args.tool_replay is not None and args.tool_replay.exists():
            sft_records.extend(load_sft_records(args.tool_replay))
            sft_systems.update(load_raw_systems_by_prompt(args.tool_replay))

        encoded_sft: List[Tuple[mx.array, int, float]] = []
        for rec in sft_records:
            sys_prompt = sft_systems.get(rec.prompt, DEFAULT_SYSTEM_PROMPT)
            encoded = encode_pair(tokenizer, sys_prompt, rec.prompt, rec.completion, args.max_seq_len)
            if encoded is not None:
                tokens, prompt_len = encoded
                encoded_sft.append((tokens, prompt_len, rec.weight))

        encoded_kto: List[Tuple[mx.array, int, bool, float]] = []
        if not args.skip_kto and args.kto_data is not None:
            kto_records: List[KTORecord] = load_kto_records(args.kto_data)
            kto_systems = load_raw_systems_by_prompt(args.kto_data)
            for rec in kto_records:
                sys_prompt = kto_systems.get(rec.prompt, DEFAULT_SYSTEM_PROMPT)
                encoded = encode_pair(tokenizer, sys_prompt, rec.prompt, rec.completion, args.max_seq_len)
                if encoded is not None:
                    tokens, prompt_len = encoded
                    encoded_kto.append((tokens, prompt_len, rec.desirable, rec.weight))
            if args.kto_max_examples > 0:
                encoded_kto = encoded_kto[: args.kto_max_examples]

        if not encoded_sft:
            raise RuntimeError("No valid SFT examples encoded.")
        if not args.skip_kto and not encoded_kto:
            raise RuntimeError("No valid KTO examples encoded.")

        sft_metrics = run_sft_stage(
            model,
            encoded_sft,
            num_layers=args.num_layers,
            epochs=args.sft_epochs,
            lr=args.sft_lr,
            accum_steps=args.sft_accum_steps,
            rng=rng,
        )
        sft_adapter_dir = args.output_dir / "sft_adapter"
        save_lora_adapter(
            model,
            sft_adapter_dir,
            args.num_layers,
            args.rank,
            args.scale,
            lora_keys=lora_keys,
        )

        ref_pass_seconds = 0.0
        kto_metrics: Optional[Dict] = None
        if not args.skip_kto:
            ref_logps, ref_pass_seconds = compute_reference_logprobs(
                model, encoded_kto, num_layers=args.num_layers
            )
            kto_metrics = run_kto_stage(
                model,
                encoded_kto,
                ref_logps=ref_logps,
                num_layers=args.num_layers,
                epochs=args.kto_epochs,
                lr=args.kto_lr,
                beta=args.kto_beta,
                batch_size=args.kto_batch_size,
                sft_anchor_weight=args.sft_anchor_weight,
                rng=rng,
            )
            kto_adapter_dir = args.output_dir / "kto_adapter"
            save_lora_adapter(
                model,
                kto_adapter_dir,
                args.num_layers,
                args.rank,
                args.scale,
                lora_keys=lora_keys,
            )

        peak_gb = round(mx.get_peak_memory() / 1e9, 3)
        metrics = {
            "model": args.model,
            "model_type": model_type,
            "lora_keys": lora_keys,
            "num_layers": args.num_layers,
            "rank": args.rank,
            "scale": args.scale,
            "grad_checkpoint": bool(args.grad_checkpoint),
            "trainable_params": trainable_params,
            "total_params": total_params,
            "sft_examples": len(encoded_sft),
            "kto_examples": len(encoded_kto),
            "peak_gpu_gb": peak_gb,
            "ref_logp_pass_seconds": ref_pass_seconds,
            "sft": sft_metrics,
            "kto": kto_metrics,
        }
        args.output_dir.mkdir(parents=True, exist_ok=True)
        (args.output_dir / "metrics.json").write_text(
            json.dumps(metrics, indent=2, sort_keys=True),
            encoding="utf-8",
        )
        print(json.dumps(metrics, indent=2, sort_keys=True))
    finally:
        restore_grad_checkpoint(patched_ckpt)
        restore_attention(patched_attn)


if __name__ == "__main__":
    main()
