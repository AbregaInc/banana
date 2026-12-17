#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../../.."
ROOT=${BANANA_VOCAB_CACHE:-$PWD/.build/voice-vocab}
HERE=$PWD/tools/voice/vocab
OUT=$PWD/private/voice-evidence/vocab-bench
CORPUS=$HERE/corpus.json
SIZES="25,100,250"
QWEN_REPAIR_MODEL="$HOME/Library/Application Support/Banana Pi/Models/Qwen3.5-4B-4bit@0e7ffd5c629e"

mkdir -p "$ROOT/Sources/VoiceVocab" "$ROOT/parakeet-ctc-110m-coreml" "$ROOT/audio" "$OUT"
if [[ ! -x "$ROOT/.venv/bin/python" ]]; then
    uv venv --python 3.11 "$ROOT/.venv"
fi
PY=$ROOT/.venv/bin/python
if ! "$PY" -c "import soundfile, scipy" >/dev/null 2>&1; then
    uv pip install --python "$PY" -r tools/voice/asr/requirements.txt
fi
if [[ ! -d "$ROOT/FluidAudio" || ! -d "$ROOT/q8" || ! -d "$ROOT/v3" ]]; then
    "$PY" -B tools/voice/asr/fixtures.py "$ROOT" --models-only
fi

cp "$HERE/Package.swift" "$ROOT/Package.swift"
cp "$HERE/main.swift" "$ROOT/Sources/VoiceVocab/main.swift"
cp "$PWD/Banana/Voice/VoiceVocabulary.swift" "$ROOT/Sources/VoiceVocab/VoiceVocabulary.swift"

tools/agents/xcode-lock.sh swift build --package-path "$ROOT" -c release -j 5
BINARY="$(swift build --package-path "$ROOT" -c release -j 5 --show-bin-path)/VoiceVocab"

"$PY" -B -c "import json, pathlib, sys; sys.path.insert(0, '$HERE'); import bench; c=json.loads(pathlib.Path('$CORPUS').read_text()); bench.render_wavs(c, pathlib.Path('$ROOT/audio'))"
typeset -a WAVS
WAVS=("$ROOT"/audio/*.wav(N))

"$BINARY" parakeet-suite "$ROOT/v3" "$ROOT/parakeet-ctc-110m-coreml" "$CORPUS" "$SIZES" "$OUT/parakeet.jsonl" "${WAVS[@]}"
"$BINARY" cohere-suite "$ROOT/q8" "$ROOT/parakeet-ctc-110m-coreml" "$CORPUS" "$SIZES" "$OUT/cohere.jsonl" "${WAVS[@]}"

OBS=("$OUT/parakeet.jsonl" "$OUT/cohere.jsonl")
if [[ -d "$QWEN_REPAIR_MODEL" ]]; then
    if [[ "${REUSE_QWEN:-0}" != 1 || ! -s "$OUT/cohere_qwen_repair.jsonl" ]]; then
        uv run --no-project --python 3.12 --with mlx-lm \
            python3 -B "$HERE/llm_repair.py" \
            --model-dir "$QWEN_REPAIR_MODEL" \
            --corpus "$CORPUS" \
            --input "$OUT/cohere.jsonl" \
            --output "$OUT/cohere_qwen_repair.jsonl" \
            --sizes "$SIZES"
    fi
    OBS+=("$OUT/cohere_qwen_repair.jsonl")
fi

if [[ "${REUSE_QWEN:-0}" = 1 && -s "$OUT/qwen_asr.jsonl" ]]; then
    OBS+=("$OUT/qwen_asr.jsonl")
elif uv run --no-project --python 3.12 --with mlx-audio \
    python3 -B "$HERE/qwen_asr.py" \
    --corpus "$CORPUS" \
    --audio-dir "$ROOT/audio" \
    --output "$OUT/qwen_asr.jsonl" \
    --sizes "$SIZES" \
    --error-file "$OUT/qwen_asr_error.txt"; then
    OBS+=("$OUT/qwen_asr.jsonl")
fi

"$PY" -B "$HERE/bench.py" \
    --corpus "$CORPUS" \
    --audio-dir "$ROOT/audio" \
    --observations "${OBS[@]}" \
    --output-dir "$OUT"
