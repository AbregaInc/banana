#!/bin/bash
# Prepare a signed archive/export; upload only when explicitly requested.
# Both platforms use the existing primary app identity and production service.
# TestFlight carries production features, with Email compiled out. The `appstore` flavour
# is the App Store app: the same identity, configuration AppStore, only the modules
# BANANA_APP_STORE_MODULES lists (Config/Base.xcconfig). Without it, Stable as always.
#
#   tools/testflight.sh ios|mac BUILD [prepare]   archive, check, export (no upload)
#   tools/testflight.sh ios|mac BUILD upload      export with destination upload
#   tools/testflight.sh ios|mac BUILD check       archive and check only (tools/preflight.sh). The
#                                                 archive stays in the derived data, and prepare
#                                                 adopts it when it is the same commit and build:
#                                                 xcodebuild archive starts from empty
#                                                 intermediates every time, so a second archive of
#                                                 the same source is never incremental
#   tools/testflight.sh ios|mac BUILD MODE appstore   the same, for the App Store app
set -euo pipefail
cd "$(dirname "$0")/.."
usage() { echo 'Usage: tools/testflight.sh ios|mac BUILD_NUMBER [prepare|upload|check] [appstore]'; }
if [[ "${1:-}" == --help ]]; then usage; exit 0; fi
platform=${1:-}
build=${2:-}
mode=${3:-prepare}
flavour=${4:-stable}
[[ "$platform" == ios || "$platform" == mac ]] || { usage >&2; exit 2; }
[[ "$build" =~ ^[1-9][0-9]*$ ]] || { usage >&2; exit 2; }
[[ "$mode" == prepare || "$mode" == upload || "$mode" == check ]] || { usage >&2; exit 2; }
[[ "$flavour" == stable || "$flavour" == appstore ]] || { usage >&2; exit 2; }
[[ $# -le 4 ]] || { usage >&2; exit 2; }
# Nothing goes to Apple until the owner says so, for this build and this commit (tools/release/approval.py).
# The first thing an upload does, before it touches the tree, a key or an archive.
if [[ "$mode" == upload ]]; then
  python3 "$(dirname "$0")/release/approval.py" require upload "$platform:$build" --bind-revision || exit 3
fi
version=${BANANA_TESTFLIGHT_VERSION:-$(sed -n 's/^ *MARKETING_VERSION: *"\([0-9.]*\)".*/\1/p' project.yml | head -1)}
[[ "$version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo 'Invalid TestFlight version.' >&2; exit 2; }
[[ "$mode" == check || -z "$(git status --porcelain --untracked-files=normal)" ]] || {
  echo 'Commit the reviewed source before preparing a traceable build.' >&2; exit 1;
}
# The App Store app carries no optional module: nothing it compiles may name a module's type (seconds, not an archive).
if [[ "$flavour" == appstore ]]; then python3 tools/modules/fences.py || exit 1; fi
. tools/config.sh require
: "${ASC_KEY_ID:?Set ASC_KEY_ID}" "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID}"
key_path="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8}"
[[ -f "$key_path" ]] || { echo 'App Store Connect signing key is missing.' >&2; exit 1; }
revision=$(git rev-parse HEAD)
[[ "$mode" != check ]] || revision=$(banana_source_revision)
team=$(banana_setting DEVELOPMENT_TEAM)
[[ -n "$team" ]] || { echo 'DEVELOPMENT_TEAM is missing.' >&2; exit 1; }
# Stable and the App Store app keep their archives apart: one build number can have both.
lane=testflight configuration=TestFlight channel=testflight
[[ "$flavour" == stable ]] || { lane=appstore; configuration=AppStore; channel=appstore; }
root=".build/$platform-$lane"
archive="$root/Banana-$build.xcarchive"
export_path="$root/$mode-$build"
checked=".build/$platform-$lane-check/Banana-$build.xcarchive"
if [[ "$mode" == check ]]; then
  # Rechecking a prepared candidate must not rebuild/re-sign it and invalidate its launch proof.
  if [[ ! -d "$archive" ]]; then
    archive=$checked
  fi
fi
[[ "$mode" == upload || "$mode" == check || ( ! -e "$archive" && ! -e "$export_path" ) ]] || {
  echo 'That build already has retained artifacts. Use a new build number.' >&2; exit 1;
}
scheme=Banana
platform_args=(-destination 'generic/platform=iOS')
derived=.build/ios-prod
if [[ "$platform" == mac ]]; then
  scheme=BananaMac
  platform_args=(-destination 'generic/platform=macOS' ARCHS=arm64)
  derived=.build/mac-check
fi
if [[ "$flavour" == appstore ]]; then
  scheme="${scheme}AppStore"
fi
mkdir -p "$root"
options=$(mktemp -t banana-testflight)
trap 'result=$?; rm -f "$options"; exit "$result"' EXIT
python3 - "$options" "$team" "$mode" "$platform" "$flavour" <<'PY'
import plistlib, sys
options = plistlib.load(open('TestFlightExportOptions.plist', 'rb'))
options['teamID'] = sys.argv[2]
# Inspect the actual distribution-signed Mac package before sending that same
# package. Xcode's upload export does not catch resource-bundle signer mismatches.
inspect_mac = sys.argv[4:] == ['mac', 'appstore']
options['destination'] = 'upload' if sys.argv[3] == 'upload' and not inspect_mac else 'export'
with open(sys.argv[1], 'wb') as output: plistlib.dump(options, output)
PY
auth=(-allowProvisioningUpdates -authenticationKeyPath "$key_path"
      -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
identity_ok() {  # identity_ok ARCHIVE: one primary app with this commit, build, bundle id and channel
  python3 - "$1" "$revision" "$build" "$(banana_setting BANANA_BUNDLE_ID)" "$channel" "$version" <<'PY'
import pathlib, plistlib, sys
root = pathlib.Path(sys.argv[1]) / "Products/Applications"
apps = list(root.glob("*.app"))
if len(apps) != 1: sys.exit("Archive must contain one primary app")
p = apps[0] / "Info.plist"
if not p.exists(): p = apps[0] / "Contents/Info.plist"
info = plistlib.load(p.open("rb"))
expected = {"BananaSourceCommit": sys.argv[2], "CFBundleVersion": sys.argv[3],
            "CFBundleIdentifier": sys.argv[4], "BananaReleaseChannel": sys.argv[5], "CFBundleShortVersionString": sys.argv[6]}
sys.exit(0 if all(info.get(k) == v for k, v in expected.items()) else "Archive identity, channel or source does not match")
PY
}
if [[ "$mode" == prepare && ! -d "$archive" && -d "$checked" ]]; then
  if identity_ok "$checked" 2>/dev/null; then
    mv "$checked" "$archive"
    echo "Adopted the preflight archive of $revision, build $build"
  fi
  rmdir ".build/$platform-$lane-check" 2>/dev/null || true
fi
if [[ ! -d "$archive" ]]; then
xcodegen generate
banana_xcode -project Banana.xcodeproj -scheme "$scheme" -configuration "$configuration" \
  "${platform_args[@]}" -derivedDataPath "$derived" -archivePath "$archive" \
  BANANA_UNRELEASED=NO BANANA_LOCAL_AI=YES BANANA_LOCAL_EMAIL=NO \
  "CURRENT_PROJECT_VERSION=$build" "MARKETING_VERSION=$version" "BANANA_SOURCE_COMMIT=$revision" \
  "${auth[@]}" archive
fi
identity_ok "$archive"
tools/check-release.sh "$archive"
if [[ "$mode" == check ]]; then printf '%s check passed: %s %s\n' "$configuration" "$platform" "$build"; exit 0; fi
if [[ "$platform" == mac && "$flavour" == appstore && "$mode" == upload ]]; then
  # Read-only. Visible tests are a separate, deliberate run on the dedicated test desktop.
  python3 tools/mac-release-tests.py verify "$archive"
fi
# Xcode adds a provisioning profile during export. The installer runs as root,
# so a restrictive umask would leave this file unreadable to the app's users.
(umask 022
 xcodebuild -exportArchive -archivePath "$archive" -exportPath "$export_path" \
   -exportOptionsPlist "$options" "${auth[@]}")
if [[ "$platform" == mac && "$flavour" == appstore ]]; then
  packages=("$export_path"/*.pkg)
  [[ ${#packages[@]} == 1 && -f "${packages[0]}" ]] || { echo 'Expected one exported Mac package' >&2; exit 1; }
  python3 tools/check-mac-package.py "${packages[0]}"
  if [[ "$mode" == upload ]]; then
    # Validate remotely, then upload the exact package inspected above. --wait
    # surfaces asynchronous ingestion failures instead of treating delivery as acceptance.
    API_PRIVATE_KEYS_DIR="$(dirname "$key_path")" xcrun altool --validate-app "${packages[0]}" \
      --api-key "$ASC_KEY_ID" --api-issuer "$ASC_ISSUER_ID"
    API_PRIVATE_KEYS_DIR="$(dirname "$key_path")" xcrun altool --upload-package "${packages[0]}" --wait \
      --api-key "$ASC_KEY_ID" --api-issuer "$ASC_ISSUER_ID"
  fi
fi
python3 - "$root/build-$build.json" "$platform" "$build" "$revision" "$mode" "$channel" <<'PY'
import json, sys
with open(sys.argv[1], 'w') as output:
    json.dump(dict(platform=sys.argv[2], build=sys.argv[3], revision=sys.argv[4],
                   channel=sys.argv[6], environment='production', action=sys.argv[5]), output, indent=2)
PY
printf '%s %s complete: %s\n' "$configuration" "$mode" "$archive"
# The approval covered this one upload: spent.
[[ "$mode" != upload ]] || python3 tools/release/approval.py consume upload "$platform:$build"
