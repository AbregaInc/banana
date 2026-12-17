#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
if [[ $# -ne 1 || -e "$1" ]]; then
    echo "Usage: $0 <new-output-folder>" >&2
    exit 2
fi
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
source_revision=7684d3846e4492e2b169816c6260e3509b86a153
model=AmphionLive/AmphionLive-1.0-1.7B-MLX-4bit
revision=25fc7abe8623045514ef7684cd5e1557e00737c6
weights=${BANANA_AMPHION_MODEL:-$work/model}
export HF_HUB_DISABLE_IMPLICIT_TOKEN=1
curl -fsSL "https://codeload.github.com/AmphionTeam/AmphionLive/tar.gz/$source_revision" |
    tar xz -C "$work" --strip-components=1 "AmphionLive-$source_revision/mac"
uv venv --python 3.12 "$work/env"
uv pip install --python "$work/env/bin/python" --only-binary :all: mlx==0.32.5 mlx-lm==0.32.2 \
    numpy==2.5.5 scipy==1.18.1 soundfile==0.14.0 transformers==5.27.1 \
    safetensors==0.8.0 huggingface-hub==2.7.0
if [[ ! -d "$weights" ]]; then
    "$work/env/bin/hf" download "$model" --revision "$revision" --local-dir "$weights"
fi
"$work/env/bin/hf" cache verify "$model" --revision "$revision" --local-dir "$weights" --fail-on-missing-files
PYTHONPATH="$work/mac" nice -n 10 "$work/env/bin/python" -B "$here/benchmark.py" \
    --model "$weights" --label amphionlive-1.0-1.7b-mlx-4bit-dots --out "$1"
