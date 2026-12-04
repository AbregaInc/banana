#!/bin/sh
set -e
config="${CONFIG:-Release}"

variant="${1:-beta}"
case "$variant" in
  prod) unreleased=NO; scheme=Banana;     app="Banana.app";      suffix="";;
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
  BANANA_SOURCE_COMMIT="$(banana_source_revision)" ${BUILD_NUMBER:+"CURRENT_PROJECT_VERSION=$BUILD_NUMBER"} \
  -destination "id=$device" -derivedDataPath ".build/ios-$variant" \
  -allowProvisioningUpdates -quiet build

built=".build/ios-$variant/Build/Products/$config-iphoneos/$app"
made=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$built/Info.plist")
[ "$made" = "$bundle" ] || { echo "Built $made, expected $bundle. Not installing."; exit 1; }
xcrun devicectl device install app --device "$device" "$built"
[ "$variant" = prod ] || touch ".build/ios-$variant/.keep-build"
echo "Installed $app ($bundle) to $device"

if [ "$variant" = "prod" ]; then
  uuid='[0-9A-Fa-f]\{8\}-[0-9A-Fa-f]\{4\}-[0-9A-Fa-f]\{4\}-[0-9A-Fa-f]\{4\}-[0-9A-Fa-f]\{12\}'
  hwudid='[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}'
  uuidE='[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}'
  watch=$(xcrun devicectl list devices 2>/dev/null \
    | grep -E "Watch" | grep -Ev "unavailable|simulated" \
    | grep -oE "$hwudid|$uuidE" | head -1)

  set +e
  watch_ok=0
  if [ -z "$watch" ]; then
    echo "No paired Watch found."
  else
    case "$watch" in
      0000*) watchUDID="$watch" ;;
      *) watchUDID=$(xcrun devicectl device info details --device "$watch" 2>/dev/null \
           | awk -F': ' 'tolower($0) ~ /udid:/ {gsub(/ /,"",$2); print $2; exit}') ;;
    esac
    case "$watchUDID" in
      000*-*) : ;;
      *)
        echo "Could not read the Watch's hardware UDID (got: '$watchUDID')."
        echo "The Watch is usually listed but not yet ready. Unlock it, keep it on your wrist"
        echo "near this Mac, and run this again."
        watchUDID=""
        ;;
    esac
    [ -n "$watchUDID" ] && echo "Building the Watch app for $watchUDID…"
    [ -n "$watchUDID" ] \
      && banana_xcodebuild -project Banana.xcodeproj -scheme BananaWatch -configuration "$config" ${BUILD_NUMBER:+"CURRENT_PROJECT_VERSION=$BUILD_NUMBER"} \
      -destination "id=$watchUDID" -derivedDataPath ".build/ios-$variant-watch" \
      -allowProvisioningUpdates -quiet build \
      && xcrun devicectl device install app --device "$watch" \
           ".build/ios-$variant-watch/Build/Products/$config-watchos/BananaWatch.app" \
      && watch_ok=1
  fi
  set -e

  if [ "$watch_ok" = "1" ]; then
    echo "Installed BananaWatch. Both sides now match."
  else
    echo
    echo "============================================================"
    echo " WARNING: the phone was updated and the WATCH WAS NOT."
    echo " The two are now running different builds."
    echo
    echo " Watch installs need it UNLOCKED, on-wrist, and near this Mac."
    echo " Retry this script, or run the BananaWatch scheme from Xcode."
    echo " Settings > Versions in the app shows which build each side is on."
    echo "============================================================"
  fi
fi
