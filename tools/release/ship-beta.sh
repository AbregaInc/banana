#!/bin/bash
set -uo pipefail
SELF="$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")"; ARGS=("$@")
cd "$(dirname "$0")/../.."
. tools/release/lib.sh

build=${1:-}; shift || true
[[ "$build" =~ ^[1-9][0-9]*$ ]] || { echo 'Usage: tools/release/ship-beta.sh N --notes-file F [--version V] [--feed-notes TEXT] [--testflight | --public-beta --what-to-test F --review-notes F] [--install-devices] [--install-mac] [--unit CLASSES] [--skip-preflight] [--dry-run]'; exit 2; }
notes="" feed_notes="" version="" install_mac=0 preflight=1 ios=0 unit=()
testflight=0 public=0 what="" review=""
while [ $# -gt 0 ]; do
  case "$1" in
    --notes-file) notes=$2; shift 2 ;;
    --feed-notes) feed_notes=$2; shift 2 ;;
    --version) version=$2; shift 2 ;;
    --testflight) testflight=1; shift ;;
    --public-beta) testflight=1; public=1; shift ;;
    --what-to-test) what=$2; shift 2 ;;
    --review-notes) review=$2; shift 2 ;;
    --install-mac) install_mac=1; shift ;;
    --skip-preflight) preflight=0; shift ;;
    --unit) unit=($2); shift 2 ;;
    --install-devices) ios=1; shift ;;
    --skip-ios) ios=0; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    *) die "unknown option $1" ;;
  esac
done
[ -f "$notes" ] || die "--notes-file FILE is required"
if [ "$public" = 1 ]; then
  [ -f "$what" ] && [ -f "$review" ] || die "--public-beta requires --what-to-test and --review-notes files"
elif [ -n "$what" ] || [ -n "$review" ]; then
  die "--what-to-test and --review-notes require --public-beta"
fi
release_from_main "$SELF" "${ARGS[@]}"
version=${version:-$(last_release_version)}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "no user version (pass --version)"
[ -n "$feed_notes" ] || feed_notes=$(grep -v -e '^#' -e '^Source:' -e '^Released:' -e '^[[:space:]]*$' "$notes" | head -1 | sed -E 's/^[-*] +//')
export BANANA_TESTFLIGHT_VERSION="$version"
export DRY_RUN

if [ "$DRY_RUN" = 1 ]; then OUT=$(mktemp -d "${TMPDIR:-/tmp}/ship-beta-$build.XXXXXX"); else OUT=private/releases/beta-$build; fi
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd -P)
trap 'release_priority_end; summary' EXIT
say "Ship Beta $version ($build) from $(git rev-parse --short HEAD) (origin/main)$([ "$DRY_RUN" = 1 ] && echo ', dry run')"
say "  feed notes: $feed_notes"
say "  output: $OUT"

plan=$OUT/plan.json
if [ "$DRY_RUN" != 1 ] && [ "$testflight" = 0 ] && [ -f "$plan" ] && [ "$(plan_field "$plan" sourceCommit)" != "$(git rev-parse HEAD)" ]; then
  remote_tag "$(plan_field "$plan" tag)"
  if [ $? = 2 ] && ! git rev-parse -q --verify "refs/tags/$(plan_field "$plan" tag)" > /dev/null; then
    say "  replacing the plan of $(plan_field "$plan" sourceCommit | cut -c1-8): build $build was never tagged"
    rm -rf "$plan" "$OUT/package"
  fi
fi
if [ "$DRY_RUN" != 1 ] && [ -f "$plan" ] && [ "$(plan_field "$plan" sourceCommit)" = "$(git rev-parse HEAD)" ]; then
  say "  resuming the release of $(git rev-parse --short HEAD): finished steps are skipped"
fi

if ! require_clean_tree; then
  [ "$DRY_RUN" = 1 ] || die "commit or remove these first: a release is made from a clean commit"
  say "  (dry run continues; a real run stops here, and the plan below needs a clean tree)"
fi

if [ "$preflight" = 1 ] && [ "$DRY_RUN" != 1 ]; then
  approvals=("beta:direct:$build")
  if [ "$testflight" = 1 ] && ! uploaded ios beta "$build"; then approvals+=("beta:ios:$build"); fi
  for scope in "${approvals[@]}"; do
    python3 tools/release/approval.py require upload "$scope" --bind-revision || die "approval missing: nothing was built"
  done
  if [ "$public" = 1 ]; then
    python3 tools/release/approval.py require beta "$build" --bind-revision || die "approval missing: nothing was built"
  fi
fi

if [ "$testflight" = 1 ]; then require_open_version ios beta "$build" "$version"; fi

release_priority "ship-beta $build"

step plan
[ "$DRY_RUN" = 1 ] && rm -f "$plan"   # a dry run plans into its temp folder every time
mac_plan beta "$version" "$build" "$plan"
step_done

if [ "$preflight" = 1 ]; then
  if [ "$testflight" = 1 ]; then unit=(--testflight ${unit[@]+"${unit[@]}"}); fi
  if [ "$ios" = 1 ]; then unit=(--ios ${unit[@]+"${unit[@]}"}); fi
  unit=(--reuse --package "$(printf '%q ' tools/release/package-mac.sh beta "$plan" "$notes" "$feed_notes" "$OUT")" ${unit[@]+"${unit[@]}"})
  release_preflight beta "$build" "$version" ${unit[@]+"${unit[@]}"}
else
  [ "$DRY_RUN" = 1 ] || require_clean_tree || die "commit or remove these first"
fi

if [ "$testflight" = 1 ]; then
  if [ "$public" = 1 ]; then
    run python3 tools/release/approval.py require beta "$build" --bind-revision || die "public beta approval required"
  fi
  apple_uploads beta "$build" ios
fi

if [ "$public" = 1 ]; then
  step "public beta group and What to Test"
  if [ "$DRY_RUN" = 1 ]; then
    say "  would wait until App Store Connect has processed iOS build $build"
  else
    deadline=$(( $(date +%s) + ${BANANA_ASC_WAIT:-3600} ))
    until attempt=$(python3 tools/asc-public-beta.py "$build" --what-to-test "$what" --review-notes "$review" 2>&1); do
      printf '%s\n' "$attempt" >> "$STEP_LOG"
      grep -q 'wait until Apple' <<< "$attempt" || die "asc-public-beta.py failed; see $STEP_LOG"
      [ "$(date +%s)" -lt "$deadline" ] || die "build $build is still processing after an hour; run tools/asc-public-beta.py later"
      sleep 60
    done
  fi
  run python3 tools/asc-public-beta.py "$build" --what-to-test "$what" --review-notes "$review" --apply ||
    die "adding $build to the public beta failed"
  step_done
fi

ios_status=skipped ios_job=""
if [ "$ios" = 1 ]; then
  step "iOS Beta build"
  build_ios_beta "$build" "$version" || die "iOS Beta build failed"
  if [ "$DRY_RUN" != 1 ]; then
    python3 - "$IOS_BETA_APP" "$plan" <<'PY' || die "the built app is not the planned one"
import json, plistlib, sys
info = plistlib.load(open(sys.argv[1] + "/Info.plist", "rb")); plan = json.load(open(sys.argv[2]))
wrong = {k: (info.get(k), v) for k, v in {"BananaSourceCommit": plan["sourceCommit"], "CFBundleVersion": plan["version"],
         "BananaReleaseChannel": "beta"}.items() if info.get(k) != v}
sys.exit(f"  mismatch: {wrong}" if wrong else 0)
PY
    run codesign --verify --deep --strict "$IOS_BETA_APP" || die "the iOS app's signature does not verify"
  fi
  step_done

  step "iOS Beta install"
  bundle=$( [ "$DRY_RUN" = 1 ] && echo '<beta bundle id>' || /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$IOS_BETA_APP/Info.plist")
  installable=".build/ios-install/Banana Beta.app"
  run python3 tools/release/devices.py cancel phone ipad
  run rm -rf .build/ios-install
  run mkdir -p .build/ios-install
  run cp -Rc "$IOS_BETA_APP" "$installable" || die "could not copy the iOS app for its installs"
  ios_install() {
    run python3 tools/release/devices.py run phone ipad --wait 30 --later 12 --log "$OUT/ios-install-devices.log" -- \
      xcrun devicectl device install app --device '{id}' "$PWD/$installable" --timeout 180 || return 1
    run python3 tools/release/devices.py run phone ipad --wait 0 --retries 1 --log "$OUT/ios-launch-devices.log" -- \
      xcrun devicectl device process launch --device '{id}' "$bundle" --terminate-existing --timeout 30 ||
      say "  not every device opened it; the install above is what counts"
  }
  if [ "$DRY_RUN" = 1 ]; then
    ios_install
  else
    touch .build/ios-beta/.keep-build .build/ios-install/.keep-build
    STEP_IOS_LOG=$STEP_LOG
    ios_install > "$OUT/ios-install.out" 2>&1 &
    ios_job=$!
    say "  installing on the phone and iPad beside the Mac release; a locked or unreachable device no longer holds it up"
  fi
  step_done
fi

if [ "$DRY_RUN" = 1 ] && [ "$preflight" = 1 ]; then
  say "  (the preflight's package step above notarizes and uploads the draft; a real run finishes what it left)"
else
  mac_package beta "$plan" "$feed_notes" "$OUT"
  mac_draft beta "$plan" "$notes" "$OUT"
fi
mac_publish beta "$plan" "$notes" "$OUT"

if [ "$install_mac" = 1 ]; then
  step "install on this Mac"
  run tools/release/install-mac.sh beta "$OUT/package/Banana.dmg" || die "Mac install failed"
  step_done
fi

release_priority_end

if [ -n "${ios_job:-}" ]; then
  step "iOS Beta install result"
  if wait "$ios_job"; then ios_status=ok; else ios_status=FAIL; fi
  sed 's/^/  /' "$OUT/ios-install.out"
  grep -h '^later' "$STEP_IOS_LOG" 2>/dev/null | sed 's/^/  /'
  [ "$ios_status" = ok ] || say "  retry: tools/release/devices.py run phone ipad -- xcrun devicectl device install app --device {id} \"$IOS_BETA_APP\""
  step_done "$ios_status"
fi
[ "$ios_status" != FAIL ] || die "shipped, but an iOS device was not updated (see the iOS Beta install result)"
if [ "$DRY_RUN" = 1 ]; then say "Dry run of Beta $version ($build) complete: nothing was changed."; else say "Beta $version ($build) shipped."; fi
