#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
usage() { echo 'Usage: tools/testflight.sh ios|mac BUILD_NUMBER [prepare|upload|check] [beta|appstore]'; }
if [[ "${1:-}" == --help ]]; then usage; exit 0; fi
platform=${1:-}
build=${2:-}
mode=${3:-prepare}
flavour=${4:-beta}
[[ "$platform" == ios || "$platform" == mac ]] || { usage >&2; exit 2; }
[[ "$build" =~ ^[1-9][0-9]*$ ]] || { usage >&2; exit 2; }
[[ "$mode" == prepare || "$mode" == upload || "$mode" == check ]] || { usage >&2; exit 2; }
case "$flavour" in
  stable|appstore) flavour=appstore ;;
  beta|testflight) flavour=beta ;;
  *) usage >&2; exit 2 ;;
esac
[[ $# -le 4 ]] || { usage >&2; exit 2; }
if [[ "$platform" == mac && "$flavour" == beta ]]; then
  echo 'Mac Beta ships by direct download. Use tools/release/ship-beta.sh.' >&2
  exit 2
fi
if [[ "$mode" == upload ]]; then
  python3 "$(dirname "$0")/release/approval.py" require upload "$flavour:$platform:$build" --bind-revision || exit 3
fi
version=${BANANA_TESTFLIGHT_VERSION:-$(sed -n 's/^ *MARKETING_VERSION: *"\([0-9.]*\)".*/\1/p' project.yml | head -1)}
[[ "$version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo 'Invalid TestFlight version.' >&2; exit 2; }
[[ "$mode" == check || -z "$(git status --porcelain --untracked-files=normal)" ]] || {
  echo 'Commit the reviewed source before preparing a traceable build.' >&2; exit 1;
}
if [[ "$flavour" == appstore ]]; then python3 tools/modules/fences.py || exit 1; fi
. tools/config.sh require
: "${ASC_KEY_ID:?Set ASC_KEY_ID}" "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID}"
key_path="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8}"
[[ -f "$key_path" ]] || { echo 'App Store Connect signing key is missing.' >&2; exit 1; }
revision=$(git rev-parse HEAD)
[[ "$mode" != check ]] || revision=$(banana_source_revision)
team=$(banana_setting DEVELOPMENT_TEAM)
[[ -n "$team" ]] || { echo 'DEVELOPMENT_TEAM is missing.' >&2; exit 1; }
bundle=$(banana_setting BANANA_BUNDLE_ID)
host=$(banana_setting BANANA_SERVICE_HOST)
if [[ "$flavour" == appstore ]]; then
  channel=appstore configuration=AppStore environment=production email=YES suffix=AppStore
else
  channel=testflight configuration=TestFlight environment=beta email=YES suffix=Beta
  beta_host=$(banana_setting BANANA_SERVICE_HOST_BETA)
  [[ -n "$beta_host" && "$beta_host" != "$host" ]] || { echo 'TestFlight requires a separate Beta service.' >&2; exit 1; }
  host=$beta_host
fi
root=".build/$platform-$channel"
archive="$root/Banana-$build.xcarchive"
export_path="$root/$mode-$build"
checked=".build/$platform-$channel-check/Banana-$build.xcarchive"
if [[ "$mode" == check && ! -d "$archive" ]]; then archive=$checked; fi
scheme=Banana
platform_args=(-destination 'generic/platform=iOS')
derived=.build/ios-prod
if [[ "$platform" == mac ]]; then
  scheme=BananaMac
  platform_args=(-destination 'generic/platform=macOS' ARCHS=arm64)
  derived=.build/mac-check
fi
scheme+=$suffix
mkdir -p "$root"
options=$(mktemp -t banana-testflight)
trap 'result=$?; rm -f "$options"; exit "$result"' EXIT
python3 - "$options" "$team" "$mode" "$platform" <<'PY'
import plistlib, sys
options = plistlib.load(open('TestFlightExportOptions.plist', 'rb'))
options['teamID'] = sys.argv[2]
options['destination'] = 'upload' if sys.argv[3:] == ['upload', 'ios'] else 'export'
with open(sys.argv[1], 'wb') as output: plistlib.dump(options, output)
PY
auth=(-allowProvisioningUpdates -authenticationKeyPath "$key_path"
      -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
identity_ok() {  # identity_ok ARCHIVE [any-source]: one primary app with this build, bundle id and channel, and this commit and version unless any-source
  python3 - "$1" "$revision" "$build" "$bundle" "$channel" "$version" "$host" "${2:-}" <<'PY'
import pathlib, plistlib, sys
root = pathlib.Path(sys.argv[1]) / "Products/Applications"
apps = list(root.glob("*.app"))
if len(apps) != 1: sys.exit("Archive must contain one primary app")
p = apps[0] / "Info.plist"
if not p.exists(): p = apps[0] / "Contents/Info.plist"
info = plistlib.load(p.open("rb"))
expected = {"BananaSourceCommit": sys.argv[2], "CFBundleVersion": sys.argv[3],
            "CFBundleIdentifier": sys.argv[4], "BananaReleaseChannel": sys.argv[5], "CFBundleShortVersionString": sys.argv[6],
            "BananaServiceHost": sys.argv[7]}
if sys.argv[8] == "any-source":
    del expected["BananaSourceCommit"], expected["CFBundleShortVersionString"]
sys.exit(0 if all(info.get(k) == v for k, v in expected.items()) else "Archive identity, channel or source does not match")
PY
}
if [[ "$mode" == check && "$archive" == "$checked" && -d "$archive" ]] &&
   ! identity_ok "$archive" 2> /dev/null && identity_ok "$archive" any-source 2> /dev/null; then
  echo "Replacing the check archive of build $build from other source"
  rm -rf "$archive"
fi
if [[ "$mode" == prepare && -e "$export_path" && ! -d "$archive" ]]; then
  echo 'Refusing to overwrite a retained export without its archive.' >&2
  exit 1
fi
if [[ "$mode" != check && ! -d "$archive" && -d "$checked" ]]; then
  identity_ok "$checked"
  mv "$checked" "$archive"
  echo "Adopted the preflight archive of $revision, build $build"
  rmdir ".build/$platform-$channel-check" 2>/dev/null || true
elif [[ ! -d "$archive" ]]; then
  [[ "${BANANA_PROJECT_GENERATED:-0}" == 1 ]] || xcodegen generate
  banana_xcode -project Banana.xcodeproj -scheme "$scheme" -configuration "$configuration" \
    "${platform_args[@]}" -derivedDataPath "$derived" -archivePath "$archive" \
    BANANA_UNRELEASED=NO BANANA_LOCAL_AI=YES "BANANA_LOCAL_EMAIL=$email" \
    "CURRENT_PROJECT_VERSION=$build" "MARKETING_VERSION=$version" "BANANA_SOURCE_COMMIT=$revision" \
    "${auth[@]}" archive
fi
identity_ok "$archive"
tools/check-release.sh "$archive"
if [[ "$mode" == check ]]; then printf '%s check passed: %s %s\n' "$configuration" "$platform" "$build"; exit 0; fi
receipt() {
  python3 - "$1" "$root/build-$build.json" "$platform" "$build" "$revision" "$channel" "$environment" "$mode" "$version" "$bundle" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[2])
candidate = dict(zip(("platform", "build", "revision", "channel", "environment", "action", "version", "bundle"), sys.argv[3:]))
if sys.argv[1] == "write":
    data = json.dumps(candidate, indent=2) + "\n"
    if candidate["platform"] == "ios" and candidate["action"] == "upload":
        release = "beta" if candidate["channel"] == "testflight" else "stable"
        durable = pathlib.Path("private/releases") / f"{release}-{candidate['build']}" / "ios-upload.json"
        durable.parent.mkdir(parents=True, exist_ok=True)
        if not durable.exists() or durable.read_text() != data:
            with durable.open("x") as output:
                output.write(data)
    path.write_text(data)
elif not path.is_file() or json.loads(path.read_text()) != candidate:
    sys.exit("Retained export has no matching build receipt")
PY
}
if [[ "$mode" == prepare && -e "$export_path" ]]; then
  receipt verify
  echo "Reusing prepared archive $archive"
  exit 0
fi
if [[ "$platform" == mac && "$flavour" == appstore && "$mode" == upload ]]; then
  python3 tools/mac-release-tests.py verify "$archive"
fi
(umask 022
 xcodebuild -exportArchive -archivePath "$archive" -exportPath "$export_path" \
   -exportOptionsPlist "$options" "${auth[@]}")
if [[ "$platform" == mac ]]; then
  packages=("$export_path"/*.pkg)
  [[ ${#packages[@]} == 1 && -f "${packages[0]}" ]] || { echo 'Expected one exported Mac package' >&2; exit 1; }
  python3 tools/check-mac-package.py "${packages[0]}"
  if [[ "$mode" == upload ]]; then
    API_PRIVATE_KEYS_DIR="$(dirname "$key_path")" xcrun altool --validate-app "${packages[0]}" \
      --api-key "$ASC_KEY_ID" --api-issuer "$ASC_ISSUER_ID"
    API_PRIVATE_KEYS_DIR="$(dirname "$key_path")" xcrun altool --upload-package "${packages[0]}" --wait \
      --api-key "$ASC_KEY_ID" --api-issuer "$ASC_ISSUER_ID"
  fi
fi
receipt write
printf '%s %s complete: %s\n' "$configuration" "$mode" "$archive"
[[ "$mode" != upload ]] || python3 tools/release/approval.py consume upload "$flavour:$platform:$build"
