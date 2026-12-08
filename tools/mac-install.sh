#!/bin/sh
set -e
variant="${1:-beta}"
config=Release
case "$variant" in
  prod) unreleased=NO; scheme=BananaMac;     built="Banana.app";   installed="Banana.app";;
  beta) unreleased=YES; scheme=BananaMacBeta; built="Banana Beta.app"; installed="Banana Beta.app";;
  dev) unreleased=NO; scheme=BananaMacBeta; built="Banana Dev.app"; installed="Banana Dev.app"; config=DevelopmentCloud;;
  *) echo "usage: $0 [prod|beta|dev]"; exit 1;;
esac

cd "$(dirname "$0")/.."
. tools/config.sh require
[ "$variant" != dev ] || banana_require_dev
xcodegen generate
extra=""
if [ "${NO_ICLOUD:-}" = "1" ] && [ "$variant" != dev ]; then
  extra="CODE_SIGN_ENTITLEMENTS=BananaMac/BananaMacDebug.entitlements"
fi
# shellcheck disable=SC2086
banana_xcodebuild -project Banana.xcodeproj -scheme "$scheme" -configuration "$config" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES BANANA_UNRELEASED="$unreleased" \
  BANANA_SOURCE_COMMIT="$(banana_source_revision)" \
  -derivedDataPath .build/mac-install -allowProvisioningUpdates $extra -quiet build

product=".build/mac-install/Build/Products/$config/$built"
suffix=""
[ "$variant" != beta ] || suffix=".beta"
[ "$variant" != dev ] || suffix=".dev"
expected="$(banana_setting BANANA_BUNDLE_ID)$suffix"
made=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$product/Contents/Info.plist")
[ "$made" = "$expected" ] || { echo "Built the wrong app identity. Not installing."; exit 1; }

target="/Applications/$installed"

if pgrep -f "$target/Contents/MacOS/" >/dev/null 2>&1; then
  echo "Quitting the running $installed…"
  pkill -f "$target/Contents/MacOS/" || true
  sleep 2
fi

rm -rf "$target"
cp -R "$product" "$target"
touch .build/mac-install/.keep-build
echo "Installed $target"
echo "Relaunch it to pick this up (the old process, if any, has been quit)."
