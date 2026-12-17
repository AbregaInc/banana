#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/local-model-tests.XXXXXX")
trap 'rm -rf "$work"' EXIT
tools/agents/xcode-lock.sh -l build -- swiftc -parse-as-library -D BANANA_AI \
    Banana/Pi/LocalModel.swift Banana/Pi/PinnedModelFiles.swift \
    tools/pi-mac-inference/local-model-tests/main.swift -o "$work/check"
"$work/check"
