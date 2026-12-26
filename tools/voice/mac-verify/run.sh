#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../../.."
ROOT=$(pwd -P)
BUILD_DIR="$ROOT/.build/voice-mac-verify"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR/Sources/VoiceMacVerify"

FLUID_CHECKOUT=""
for cand in "$ROOT/.build/ios-prod/SourcePackages/checkouts/FluidAudio" "$ROOT/.build/mac-check/SourcePackages/checkouts/FluidAudio" "$ROOT/.build/sim/SourcePackages/checkouts/FluidAudio" "$HOME"/Library/Developer/Xcode/DerivedData/Banana-*/SourcePackages/checkouts/FluidAudio(N); do
  if [[ -d "$cand" ]]; then FLUID_CHECKOUT=$cand; break; fi
done
DTLN_CHECKOUT=""
for cand in "$ROOT/.build/ios-prod/SourcePackages/checkouts/dtln-aec-coreml" "$ROOT/.build/mac-check/SourcePackages/checkouts/dtln-aec-coreml" "$ROOT/.build/sim/SourcePackages/checkouts/dtln-aec-coreml" "$HOME"/Library/Developer/Xcode/DerivedData/Banana-*/SourcePackages/checkouts/dtln-aec-coreml(N); do
  if [[ -d "$cand" ]]; then DTLN_CHECKOUT=$cand; break; fi
done
if [[ -z "$FLUID_CHECKOUT" || -z "$DTLN_CHECKOUT" ]]; then
  echo "Missing local FluidAudio or dtln-aec-coreml checkout; run an Xcode build first."
  exit 1
fi

cat > "$BUILD_DIR/Package.swift" <<EOF
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VoiceMacVerify",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "$FLUID_CHECKOUT", traits: []),
        .package(path: "$DTLN_CHECKOUT")
    ],
    targets: [
        .executableTarget(
            name: "VoiceMacVerify",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "DTLNAecCoreML", package: "dtln-aec-coreml"),
                .product(name: "DTLNAec256", package: "dtln-aec-coreml")
            ],
            swiftSettings: [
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
  "$ROOT/Shared/URLPath.swift" \
  "$ROOT/Banana/Model/LinkPolicy.swift" \
  "$ROOT/Banana/Model/MeetingLinkDetection.swift" \
  "$ROOT/Banana/Voice/SmoothedVad.swift" \
  "$ROOT/Banana/Voice/VoiceCapture.swift" \
  "$ROOT/Banana/Voice/MeetingNeuralAEC.swift" \
  "$ROOT/Banana/Voice/MeetingDetectionPolicy.swift" \
  "$ROOT/Banana/Voice/PasteTransaction.swift" \
  "$ROOT/Banana/Voice/MacAudioErgonomics.swift" \
  "$ROOT/tools/voice/mac-verify/main.swift" \
  "$BUILD_DIR/Sources/VoiceMacVerify/"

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

swift package --package-path "$BUILD_DIR" resolve
tools/agents/xcode-lock.sh swift build --package-path "$BUILD_DIR" -c release -j 5
BIN="$(tools/agents/xcode-lock.sh -l build -- swift build --package-path "$BUILD_DIR" -c release --show-bin-path)/VoiceMacVerify"
"$BIN" "$@"
rm -rf "$BUILD_DIR"
