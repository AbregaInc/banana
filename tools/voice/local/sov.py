from functools import lru_cache

import numpy as np


AUDIO_TOKEN = 258881
WINDOW = 480000
STACK = 8
SAMPLES_PER_TOKEN = 160 * 2 * STACK


def prompt_tokens(tokenizer, system, count, instruction=""):
    if not isinstance(count, int) or count < 1:
        raise ValueError("Expected at least one projected audio row")
    content = [{"type": "audio"}]
    if instruction:
        content.append({"type": "text", "text": instruction})
    turns = [{"role": "system", "content": system}, {"role": "user", "content": content}]
    ids = tokenizer.apply_chat_template(turns, tokenize=True, add_generation_prompt=True,
                                        enable_thinking=False, return_dict=False)
    if ids.count(AUDIO_TOKEN) != 1:
        raise ValueError("Expected one SOV audio placeholder")
    i = ids.index(AUDIO_TOKEN)
    return ids[:i] + [AUDIO_TOKEN] * count + ids[i + 1:]


@lru_cache(maxsize=1)
def _frontend():
    from transformers import WhisperFeatureExtractor

    return WhisperFeatureExtractor(feature_size=128, sampling_rate=16000, n_fft=400, hop_length=160,
                                   chunk_length=30)


def _whisper(weights, clip):
    import mlx.core as mx
    import mlx.nn as nn

    def param(name):
        return weights["audio_tower." + name]

    def norm(x, path):
        return mx.fast.layer_norm(x, param(path + ".weight"), param(path + ".bias"), 1e-5)

    def linear(x, path, bias=True):
        y = x @ param(path + ".weight").T
        return y + param(path + ".bias") if bias else y

    mel = _frontend()(clip, sampling_rate=16000, return_tensors="np").input_features
    x = mx.array(mel.transpose(0, 2, 1), dtype=param("conv1.weight").dtype)
    for name, stride in (("conv1", 1), ("conv2", 2)):
        kernel = param(name + ".weight").transpose(0, 2, 1)
        x = nn.gelu(mx.conv1d(x, kernel, stride=stride, padding=1) + param(name + ".bias"))
    x = x + param("embed_positions.weight")
    for i in range(32):
        layer = f"layers.{i}."
        attn = layer + "self_attn."
        z = norm(x, layer + "self_attn_layer_norm")
        q, k, v = (linear(z, attn + key + "_proj", bias=key != "k")
                   .reshape(1, z.shape[1], 20, 64).transpose(0, 2, 1, 3) for key in "qkv")
        y = mx.fast.scaled_dot_product_attention(q, k, v, scale=64 ** -0.5)
        x = x + linear(y.transpose(0, 2, 1, 3).reshape(x.shape), attn + "out_proj")
        y = linear(norm(x, layer + "final_layer_norm"), layer + "fc1")
        x = x + linear(nn.gelu(y), layer + "fc2")
        mx.eval(x)
    return norm(x, "layer_norm")


def _project(weights, states):
    import mlx.core as mx
    import mlx.nn as nn

    def param(name):
        return weights["multi_modal_projector." + name + ".weight"]

    _, frames, width = states.shape
    tail = -frames % STACK
    if tail:
        states = mx.pad(states, [(0, 0), (0, tail), (0, 0)])
    stacked = states.reshape(-1, STACK * width)
    x = mx.fast.rms_norm(stacked, param("ln_pre"), 1e-6) @ param("linear_1").T
    value, gate = mx.split(x, 2, axis=-1)
    return mx.fast.rms_norm(value * nn.silu(gate), param("ln_mid"), 1e-6) @ param("linear_2").T


def encode_audio(weights, samples):
    samples = np.asarray(samples, dtype=np.float32)
    if samples.ndim != 1 or samples.size == 0 or not np.isfinite(samples).all():
        raise ValueError("Expected nonempty finite mono samples at 16 kHz")
    import mlx.core as mx

    result = []
    for start in range(0, samples.size, WINDOW):
        clip = samples[start:start + WINDOW]
        rows = (clip.size + SAMPLES_PER_TOKEN - 1) // SAMPLES_PER_TOKEN
        projection = _project(weights, _whisper(weights, clip))[:rows]
        if projection.shape != (rows, 5376) or not mx.all(mx.isfinite(projection)).item():
            raise ValueError("Invalid SOV projection")
        result.append(projection)
    return mx.concatenate(result, axis=0)
