#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../../.."
source tools/config.sh
target=${1:?choose mac, phone or pad}
shift
root=${BANANA_VOICE_CACHE:-$PWD/.build/voice-eval}
mkdir -p "$root/Sources/VoiceEval"
root=${root:A}
here=$PWD/tools/voice/asr
if [[ ! -x "$root/.venv/bin/python" ]]; then
    uv venv --python 3.11 "$root/.venv"
fi
python=$root/.venv/bin/python
uv pip install --python "$python" -r "$here/requirements.txt"
fixture_args=()
runner=$here/bench.py
if [[ ${1:-} == --spoken ]]; then
    [[ $target = mac ]] || exit 2
    shift
    fixture_args+=(--models-only)
    runner=$here/../spoken.py
fi
"$python" -B "$here/fixtures.py" "$root" "${fixture_args[@]}"
cp "$here/Package.swift" "$root"
cp "$here/main.swift" "$root/Sources/VoiceEval"
build=(--package-path "$root" -c release -j 5)
case "$target" in
    mac) ;;
    phone|pad)
        sim=$BANANA_SIM_PHONE
        if [[ $target = pad ]]; then sim=$BANANA_SIM_PAD; fi
        build+=(--scratch-path "$root/sim" --triple arm64-apple-ios26.0-simulator --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)")
        ;;
    *) exit 2 ;;
esac
tools/agents/xcode-lock.sh swift build "${build[@]}"
binary="$(swift build "${build[@]}" --show-bin-path)/VoiceEval"
command_args=("$python" -B "$runner" --root "$root" --binary "$binary" "$@")
if [[ $target = mac ]]; then
    "${command_args[@]}"
else
    tools/agents/xcode-lock.sh -l "sim-$target" -- zsh -ec '
        xcrun simctl bootstatus "$1" -b
        sim=$1
        shift
        "$@" --sim "$sim"
    ' runner "$sim" "${command_args[@]}"
fi
