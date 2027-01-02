#!/bin/bash
set -uo pipefail
SELF="$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")"; ARGS=("$@")
cd "$(dirname "$0")/../.."
. tools/release/lib.sh

build=${1:-}; shift || true
[[ "$build" =~ ^[1-9][0-9]*$ ]] || { echo 'Usage: tools/release/ship-stable.sh N --notes-file F [--version V] [--direct-mac] [--feed-notes TEXT] [--hold-mac-app-store] [--install-devices] [--unit CLASSES] [--skip-preflight] [--dry-run]'; exit 2; }
notes="" feed_notes="" version="" preflight=1 devices=0 unit=() store="ios mac" channel=appstore
while [ $# -gt 0 ]; do
  case "$1" in
    --notes-file) notes=$2; shift 2 ;;
    --feed-notes) feed_notes=$2; shift 2 ;;
    --version) version=$2; shift 2 ;;
    --public-beta|--no-public-beta|--testflight|--what-to-test|--review-notes) die "TestFlight belongs to ship-beta.sh" ;;
    --direct-mac) channel=stable; shift ;;
    --hold-mac-app-store) store=ios; shift ;;
    --skip-preflight) preflight=0; shift ;;
    --unit) unit=($2); shift 2 ;;
    --install-devices) devices=1; shift ;;
    --skip-devices) devices=0; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    *) die "unknown option $1" ;;
  esac
done
[ -f "$notes" ] || die "--notes-file FILE is required"
release_from_main "$SELF" "${ARGS[@]}"
version=${version:-$(project_setting MARKETING_VERSION)}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "no user version (pass --version)"
[ -n "$feed_notes" ] || feed_notes=$(grep -v -e '^#' -e '^Source:' -e '^Released:' -e '^[[:space:]]*$' "$notes" | head -1 | sed -E 's/^[-*] +//')
need ASC_KEY_ID ASC_ISSUER_ID
export BANANA_TESTFLIGHT_VERSION="$version"
export DRY_RUN

if [ "$DRY_RUN" = 1 ]; then OUT=$(mktemp -d "${TMPDIR:-/tmp}/ship-stable-$build.XXXXXX"); else OUT=private/releases/stable-$build; fi
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd -P)
trap 'summary' EXIT
say "Ship Stable $version ($build) from $(git rev-parse --short HEAD) (origin/main)$([ "$DRY_RUN" = 1 ] && echo ', dry run')"
say "  feed notes: $feed_notes"
say "  output: $OUT"

[ "$store" = ios ] && say "  the Mac App Store waits for its launch checks"

plan=$OUT/plan.json
resuming=0
if [ "$DRY_RUN" != 1 ] && [ -f "$plan" ]; then
  [ "$(plan_field "$plan" sourceCommit)" = "$(git rev-parse HEAD)" ] &&
    [ "$(plan_field "$plan" channel)" = "$channel" ] &&
    [ "$(plan_field "$plan" shortVersion)" = "$version" ] &&
    [ "$(plan_field "$plan" version)" = "$build" ] || die "retained plan does not match this Stable release"
  resuming=1
  say "  resuming the release of $(git rev-parse --short HEAD): finished steps are skipped"
fi

if ! require_clean_tree; then
  [ "$DRY_RUN" = 1 ] || die "commit or remove these first: a release is made from a clean commit"
  say "  (dry run continues; a real run stops here, and the plan below needs a clean tree)"
fi

if [ "$preflight" = 1 ] && [ "$DRY_RUN" != 1 ]; then
  for platform in $store; do
    uploaded "$platform" appstore "$build" ||
      python3 tools/release/approval.py require upload "appstore:$platform:$build" --bind-revision ||
      die "approval missing: nothing was built"
  done
  if [ "$channel" = stable ]; then
    { [ "$resuming" = 1 ] && [ "$(release_state "$(plan_field "$plan" tag)")" = published ]; } ||
      python3 tools/release/approval.py require upload "stable:direct:$build" --bind-revision ||
      die "approval missing: nothing was built"
  fi
fi

for platform in $store; do require_open_version "$platform" appstore "$build" "$version"; done

if [ "$resuming" = 0 ]; then
  step plan
  [ "$DRY_RUN" = 1 ] && rm -f "$plan"
  mac_plan "$channel" "$version" "$build" "$plan"
  step_done
fi

if [ "$preflight" = 1 ]; then
  [ "$store" = ios ] && unit=(--skip mac-appstore,mac-appstore-launch ${unit[@]+"${unit[@]}"})
  if [ "$channel" = stable ]; then
    unit=(--package "$(printf '%q ' tools/release/package-mac.sh stable "$plan" "$notes" "$feed_notes" "$OUT")" ${unit[@]+"${unit[@]}"})
  fi
  release_preflight "$channel" "$build" "$version" ${unit[@]+"${unit[@]}"}
else
  [ "$DRY_RUN" = 1 ] || require_clean_tree || die "commit or remove these first"
fi

apple_uploads appstore "$build" "$store"

if [ "$devices" = 1 ]; then
  step "Stable on the phone and iPad"
  if run python3 tools/release/devices.py run phone ipad --log "$OUT/ios-install-devices.log" -- \
      sh -c 'printf "yes\n" | BUILD_NUMBER="$1" RELEASE_VERSION="$2" tools/ios-install.sh prod "$3"' _ "$build" "$version" '{id}'; then
    step_done
  else
    step_done FAIL
    die "a device was not updated after the Apple uploads"
  fi
fi
if [ "$channel" = stable ]; then
  mac_release stable "$plan" "$notes" "$feed_notes" "$OUT"
else
  tag="appstore-v$version-$build"
  step "tag $tag"
  commit=$(plan_field "$plan" sourceCommit)
  if [ "$DRY_RUN" != 1 ] && git rev-parse -q --verify "refs/tags/$tag" > /dev/null; then
    [ "$(git rev-parse "$tag^{commit}")" = "$commit" ] || die "tag $tag exists on another commit"
  else
    run git tag -a "$tag" "$commit" -m "Banana App Store $version ($build)" || die "tag failed"
  fi
  run git push origin "$tag" || die "tag push failed"
  step_done
fi
if [ "$DRY_RUN" = 1 ]; then say "Dry run of Stable $version ($build) complete: nothing was changed."; else say "Stable $version ($build) uploaded. App Review and release are separate."; fi
