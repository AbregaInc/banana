#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -r "$scratch"' EXIT
if [[ "${UV_OFFLINE:-0}" == 0 ]]; then
    set -- --download "$@"
fi
uv run --no-project --no-build --python 3.11 --with-requirements "$here/requirements.txt" \
    python -B "$here/bench.py" --models "${BANANA_TTS_MODELS:-$scratch}" "$@"
