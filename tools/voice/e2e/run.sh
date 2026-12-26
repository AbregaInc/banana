#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../../.."
ROOT=$(pwd -P)
E2E_BUILD="$ROOT/.build/voice-e2e"
mkdir -p "$E2E_BUILD/Sources/VoiceE2E" "$ROOT/private/voice-evidence/e2e"

FLUID_CHECKOUT=""
for cand in "$ROOT/.build/ios-prod/SourcePackages/checkouts/FluidAudio" "$ROOT/.build/mac-check/SourcePackages/checkouts/FluidAudio" "$ROOT/.build/sim/SourcePackages/checkouts/FluidAudio" "$ROOT/.build/voice-eval/FluidAudio" "$HOME"/Library/Developer/Xcode/DerivedData/Banana-*/SourcePackages/checkouts/FluidAudio(N); do
  if [[ -d "$cand" ]]; then FLUID_CHECKOUT=$cand; break; fi
done
GRDB_CHECKOUT=""
for cand in "$ROOT/.build/ios-prod/SourcePackages/checkouts/GRDB.swift" "$ROOT/.build/mac-check/SourcePackages/checkouts/GRDB.swift" "$ROOT/.build/sim/SourcePackages/checkouts/GRDB.swift" "$HOME"/Library/Developer/Xcode/DerivedData/Banana-*/SourcePackages/checkouts/GRDB.swift(N); do
  if [[ -d "$cand" ]]; then GRDB_CHECKOUT=$cand; break; fi
done
if [[ -z "$FLUID_CHECKOUT" || -z "$GRDB_CHECKOUT" ]]; then
  echo "Missing local FluidAudio or GRDB checkout; run an Xcode build first."
  exit 1
fi
rm -f "$E2E_BUILD/Package.resolved"

ASR_MODEL=""
for cand in \
  "$ROOT/.build/voice-eval/v3" \
  "$HOME/Library/Application Support/FluidAudio/Models/parakeet-tdt-0.6b-v3" \
  "$HOME/Library/Application Support/FluidAudio/Models/parakeet-tdt-0.6b-v3-coreml"; do
  if [[ -d "$cand/JointDecisionv3.mlmodelc" ]]; then ASR_MODEL=$cand; break; fi
done
if [[ -z "$ASR_MODEL" ]]; then
  echo "Missing Parakeet v3 CoreML directory with JointDecisionv3.mlmodelc."
  exit 1
fi
MLX_MODEL="$HOME/Library/Application Support/Banana Pi/Models/Qwen3.5-4B-4bit@0e7ffd5c629e"

cat > "$E2E_BUILD/Package.swift" <<EOF
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VoiceE2E",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "$FLUID_CHECKOUT", traits: []),
        .package(path: "$GRDB_CHECKOUT")
    ],
    targets: [
        .executableTarget(
            name: "VoiceE2E",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            swiftSettings: [
                .define("BANANA_AI"),
                .define("BANANA_MODULE_NOTES"),
                .define("BANANA_FEATURE_VOICE"),
                .define("BANANA_PUBLIC"),
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
EOF

cp \
  "$ROOT/Banana/Model/LiveFilter.swift" \
  "$ROOT/Banana/Model/TranscriptModels.swift" \
  "$ROOT/Banana/Voice/SpeakerAttribution.swift" \
  "$ROOT/Banana/Model/VoiceNote.swift" \
  "$ROOT/Banana/Pi/AssistantNotePayload.swift" \
  "$ROOT/Banana/Model/NoteRepository.swift" \
  "$ROOT/Banana/Voice/VoiceVocabulary.swift" \
  "$ROOT/Banana/Voice/SpokenReply.swift" \
  "$ROOT/Banana/Pi/AssistantFailure.swift" \
  "$ROOT/Banana/Pi/AssistantSubmission.swift" \
  "$ROOT/Banana/Pi/AppleFoundationModel.swift" \
  "$ROOT/Banana/Pi/AppleRuntimeHost.swift" \
  "$ROOT/tools/voice/e2e/Support.swift" \
  "$ROOT/tools/voice/e2e/main.swift" \
  "$E2E_BUILD/Sources/VoiceE2E/"

python3 - "$FLUID_CHECKOUT/Package.swift" <<'PY'
import os, re, subprocess, sys
pkg = open(sys.argv[1]).read()
cache_dir = os.path.expanduser("~/Library/Caches/org.swift.swiftpm/artifacts")
os.makedirs(cache_dir, exist_ok=True)
for url in re.findall(r'\.binaryTarget\s*\([^)]*?url:\s*"(https://[^"]+)"', pkg, re.S):
    dest = os.path.join(cache_dir, re.sub(r'[^A-Za-z0-9]', '_', url))
    if os.path.exists(dest):
        continue
    tmp = f"{dest}.part.{os.getpid()}"
    try:
        subprocess.run(["curl", "-fsSL", "--retry", "3", "--max-time", "60", "-o", tmp, url], check=True)
        os.chmod(tmp, 0o600)
        os.replace(tmp, dest)
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)
PY
swift package --package-path "$E2E_BUILD" resolve

tools/agents/xcode-lock.sh swift build --package-path "$E2E_BUILD" -c release -j 5
BIN="$(swift build --package-path "$E2E_BUILD" -c release --show-bin-path)/VoiceE2E"

WAV_DIR=$(mktemp -d)
trap 'rm -rf "$WAV_DIR"' EXIT
say -o "$WAV_DIR/turn1.wav" --data-format=LEI16@16000 "Check my weekly sync meeting note. Who ultimately volunteered to circulate the draft and on which weekday?"
say -o "$WAV_DIR/turn2.wav" --data-format=LEI16@16000 "Did anyone agree to email the notes to everyone?"
say -o "$WAV_DIR/turn3.wav" --data-format=LEI16@16000 "How many badges will be ordered according to the weekly sync note?"
say -o "$WAV_DIR/turn4.wav" --data-format=LEI16@16000 "Who is still committed to ordering badges?"
say -o "$WAV_DIR/turn5.wav" --data-format=LEI16@16000 "What did the Swift Over Coffee podcast transcript say about Parakeet?"
say -o "$WAV_DIR/turn6_vocab.wav" --data-format=LEI16@16000 "Check my notes mentioning Noor Haddad and Parakeet."

for BACKEND in apple qwen; do
  CFG="$WAV_DIR/config-$BACKEND.json"
  REPORT="$ROOT/private/voice-evidence/e2e/report-$BACKEND.json"
  python3 - "$BACKEND" "$ROOT" "$ASR_MODEL" "$WAV_DIR" "$ROOT/tools/voice/e2e/mlx_worker.py" "$MLX_MODEL" "$REPORT" "$CFG" <<'PY'
import json, sys
backend, root, asr, wav, worker, mlx, report, out = sys.argv[1:9]
json.dump({
    "backend": backend,
    "repoRoot": root,
    "asrModelDir": asr,
    "wavDir": wav,
    "mlxWorker": worker,
    "mlxModelDir": mlx,
    "reportPath": report,
}, open(out, "w"), indent=2)
PY
  "$BIN" --config "$CFG"
done
