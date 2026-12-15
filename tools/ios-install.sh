#!/bin/sh
set -e
config="${CONFIG:-Release}"

variant="${1:-beta}"
case "$variant" in
  prod) unreleased=NO; config=AppStore; scheme=BananaAppStore;     app="Banana.app";      suffix="";;
  owner) unreleased=NO; config=OwnerDevice; scheme=BananaOwnerDevice; app="Banana.app"; suffix="";;
  beta) unreleased=YES; scheme=BananaBeta; app="Banana Beta.app"; suffix=".beta";;
  dev) unreleased=NO; scheme=BananaBeta; app="Banana Dev.app"; suffix=".dev"; config=DevelopmentCloud;;
  *) echo "usage: $0 [beta|prod|owner|dev] [device-id|--build-only]"; exit 1;;
esac
case "${BANANA_OWNER_MAIL:-}" in
  ""|YES|NO) ;;
  *) echo "BANANA_OWNER_MAIL must be YES or NO."; exit 1;;
esac

cd "$(dirname "$0")/.."
. tools/config.sh require
[ "$variant" != dev ] || banana_require_dev
bundle="$(banana_setting BANANA_BUNDLE_ID)$suffix"
if [ "${2:-}" = --build-only ]; then
  device=""
  destination="generic/platform=iOS"
else
  inventory=$(mktemp "${TMPDIR:-/tmp}/banana-ios-devices.XXXXXX")
  trap 'rm -f "$inventory"' EXIT HUP INT TERM
  xcrun devicectl list devices --json-output "$inventory" >/dev/null
  if [ -n "${2:-}" ]; then
    device=$(python3 tools/select-ios-device.py "$inventory" --device "$2")
  else
    device=$(python3 tools/select-ios-device.py "$inventory")
  fi
  destination="id=$device"
fi

if [ -n "$device" ] && [ -z "$suffix" ]; then
  target_name=$(xcrun devicectl list devices 2>/dev/null | grep "$device" | sed 's/  */ /g' | cut -d' ' -f1-3)
  printf 'This installs over the PRODUCTION app (%s) on:\n  %s  [%s]\nType yes to continue: ' "$bundle" "$target_name" "$device"
  read -r reply
  [ "$reply" = "yes" ] || { echo "Aborted."; exit 1; }
fi

xcodegen generate
banana_xcodebuild -project Banana.xcodeproj -scheme "$scheme" -configuration "$config" BANANA_UNRELEASED="$unreleased" \
  BANANA_SOURCE_COMMIT="$(banana_source_revision)" ${BUILD_NUMBER:+"CURRENT_PROJECT_VERSION=$BUILD_NUMBER"} ${RELEASE_VERSION:+"MARKETING_VERSION=$RELEASE_VERSION"} \
  ${BANANA_OWNER_MAIL:+"BANANA_OWNER_MAIL=$BANANA_OWNER_MAIL"} \
  -destination "$destination" -derivedDataPath ".build/ios-$variant" \
  -allowProvisioningUpdates -quiet build

built=".build/ios-$variant/Build/Products/$config-iphoneos/$app"
made=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$built/Info.plist")
[ "$made" = "$bundle" ] || { echo "Built $made, expected $bundle. Not installing."; exit 1; }
if [ "$variant" = prod ]; then
  tools/check-release.sh "$built"
fi
if [ "$variant" = owner ]; then
  python3 tools/modules/modules.py owner-device "$built"
  if tools/check-release.sh "$built" >/dev/null 2>&1; then
    echo "The release check accepts this owner device build. Not installing."; exit 1
  fi
fi
if [ -z "$device" ]; then
  [ "$variant" = prod ] || touch ".build/ios-$variant/.keep-build"
  echo "Built $built ($bundle)"
  exit 0
fi
xcrun devicectl device install app --device "$device" "$built"
[ "$variant" = prod ] || touch ".build/ios-$variant/.keep-build"
echo "Installed $app ($bundle) to $device"
