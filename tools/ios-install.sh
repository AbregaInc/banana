#!/bin/sh
set -e
config="${CONFIG:-Release}"

variant="${1:-beta}"
case "$variant" in
  prod) unreleased=NO; config=AppStore; scheme=BananaAppStore;     app="Banana.app";      suffix="";;
  beta) unreleased=YES; scheme=BananaBeta; app="Banana Beta.app"; suffix=".beta";;
  dev) unreleased=NO; scheme=BananaBeta; app="Banana Dev.app"; suffix=".dev"; config=DevelopmentCloud;;
  *) echo "usage: $0 [beta|prod|dev] [device-id]"; exit 1;;
esac

cd "$(dirname "$0")/.."
. tools/config.sh require
[ "$variant" != dev ] || banana_require_dev
bundle="$(banana_setting BANANA_BUNDLE_ID)$suffix"
inventory=$(mktemp "${TMPDIR:-/tmp}/banana-ios-devices.XXXXXX")
trap 'rm -f "$inventory"' EXIT HUP INT TERM
xcrun devicectl list devices --json-output "$inventory" >/dev/null
if [ -n "${2:-}" ]; then
  device=$(python3 tools/select-ios-device.py "$inventory" --device "$2")
else
  device=$(python3 tools/select-ios-device.py "$inventory")
fi

if [ "$variant" = "prod" ]; then
  target_name=$(xcrun devicectl list devices 2>/dev/null | grep "$device" | sed 's/  */ /g' | cut -d' ' -f1-3)
  printf 'This installs over the PRODUCTION app (%s) on:\n  %s  [%s]\nType yes to continue: ' "$bundle" "$target_name" "$device"
  read -r reply
  [ "$reply" = "yes" ] || { echo "Aborted."; exit 1; }
fi

xcodegen generate
banana_xcodebuild -project Banana.xcodeproj -scheme "$scheme" -configuration "$config" BANANA_UNRELEASED="$unreleased" \
  BANANA_SOURCE_COMMIT="$(banana_source_revision)" ${BUILD_NUMBER:+"CURRENT_PROJECT_VERSION=$BUILD_NUMBER"} ${RELEASE_VERSION:+"MARKETING_VERSION=$RELEASE_VERSION"} \
  -destination "id=$device" -derivedDataPath ".build/ios-$variant" \
  -allowProvisioningUpdates -quiet build

built=".build/ios-$variant/Build/Products/$config-iphoneos/$app"
made=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$built/Info.plist")
[ "$made" = "$bundle" ] || { echo "Built $made, expected $bundle. Not installing."; exit 1; }
if [ "$variant" = prod ]; then
  tools/check-release.sh "$built"
fi
xcrun devicectl device install app --device "$device" "$built"
[ "$variant" = prod ] || touch ".build/ios-$variant/.keep-build"
echo "Installed $app ($bundle) to $device"
