#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=${BANANA_COMPUTER_CACHE:-"$here/../../.build/computer-use"}
vision="$root/visionenv/bin/python"
dexter="$root/dexenv/bin/python"
if [[ $# == 1 && ( "$1" == --prepare || "$1" == --prepare-workflow ) ]]; then
    mkdir -p "$root"
    for name in vision dex; do
        if [[ "$1" == --prepare-workflow && "$name" == dex ]]; then break; fi
        env="$root/${name}env"
        deps="$here/requirements.txt"
        if [[ "$name" == dex ]]; then deps="$here/requirements-dexter.txt"; fi
        if [[ ! -x "$env/bin/python" ]]; then uv venv --python 3.13 "$env"; fi
        uv pip install --python "$env/bin/python" --only-binary :all: -r "$deps"
    done
    "$vision" -B -m playwright install --only-shell chromium
    if [[ "$1" == --prepare-workflow ]]; then
        "$vision" -B "$here/fetch.py" "$root" qwen
    else
        "$vision" -B "$here/fetch.py" "$root" dexter holo holo4b mage qwen
    fi
    exit
fi
export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 HF_HUB_DISABLE_TELEMETRY=1
test_workflow() {
    "$vision" -B -m unittest discover -s "$here" -p test_workflow.py
    "$vision" -B -m unittest discover -s "$here" -p test_handoff.py
}
if [[ $# == 1 && "$1" == --test-workflow ]]; then
    test_workflow
    exit
fi
if [[ $# == 2 && "$1" == --workflow ]]; then
    exec "$vision" -B "$here/workflow.py" "$root" "$2"
fi
if [[ $# != 1 || ! -x "$vision" || ! -x "$dexter" ]]; then
    echo "Usage: $0 --prepare followed by $0 --test or $0 <new-results-directory>" >&2
    exit 2
fi
if [[ "$1" == --test ]]; then
    "$vision" -B -m unittest discover -s "$here" -p test_bench.py
    "$vision" -B -m unittest discover -s "$here" -p test_mage.py
    test_workflow
    revision=$(PYTHONPATH="$here" "$dexter" -B -c 'from fetch import DEXTER_REVISION; print(DEXTER_REVISION)')
    source="$root/dexter-$revision"
    test -d "$source/server/src/dexter_server"
    PYTHONPATH="$source/server/src:$source/interfaces/src" "$dexter" -B -m unittest discover -s "$here" -p test_dexter.py
    exit
fi
out=$1
if [[ -e "$out" || "$out" == -* ]]; then
    echo "Choose a new results directory" >&2
    exit 2
fi
"$vision" -B "$here/fixtures.py" "$out/frames"
run_case() {
    local python=$1 adapter=$2 label=$3
    shift 3
    "$python" -B "$here/bench.py" "$adapter" --root "$root" --frames "$out/frames" --output "$out/$label.json" "$@"
}
run_case "$vision" holo holo
run_case "$dexter" dexter dexter
for adapter in mage qwen-tree qwen; do run_case "$vision" "$adapter" "$adapter"; done
for adapter in holo mage qwen holo4b; do run_case "$vision" "$adapter" "$adapter-schema" --schema; done
run_case "$vision" holo4b holo4b
run_case "$vision" mage-gui mage-gui
run_case "$vision" qwen-query qwen-query
"$vision" -B "$here/report.py" --frames "$out/frames" --output "$out/summary.json" "$out"/*.json
