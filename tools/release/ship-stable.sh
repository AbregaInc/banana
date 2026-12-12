#!/bin/bash
set -uo pipefail
SELF="$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")"; ARGS=("$@")
cd "$(dirname "$0")/../.."
. tools/release/lib.sh

build=${1:-}; shift || true
[[ "$build" =~ ^[1-9][0-9]*$ ]] || { echo 'Usage: tools/release/ship-stable.sh N --notes-file F [--version V] [--feed-notes TEXT] [--install-devices] [--unit CLASSES] [--skip-preflight] [--dry-run]'; exit 2; }
notes="" feed_notes="" version="" preflight=1 devices=0 unit=()
while [ $# -gt 0 ]; do
  case "$1" in
    --notes-file) notes=$2; shift 2 ;;
    --feed-notes) feed_notes=$2; shift 2 ;;
    --version) version=$2; shift 2 ;;
    --public-beta|--no-public-beta|--testflight|--what-to-test|--review-notes) die "TestFlight belongs to ship-beta.sh" ;;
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

if require_clean_tree; then
  say "  checking build $build is the next free one"
  probe=$(mktemp -d "${TMPDIR:-/tmp}/plan-probe.XXXXXX")
  mac_plan stable "$version" "$build" "$probe/plan.json"
  rm -rf "$probe"
elif [ "$DRY_RUN" = 1 ]; then
  say "  (dry run continues; a real run stops here, and the plan below needs a clean tree)"
else
  die "commit or remove these first: a release is made from a clean commit"
fi

if [ "$preflight" = 1 ]; then
  release_preflight stable "$build" "$version" ${unit[@]+"${unit[@]}"}
else
  [ "$DRY_RUN" = 1 ] || require_clean_tree || die "commit or remove these first"
fi

step plan
plan=$OUT/plan.json
[ "$DRY_RUN" = 1 ] && rm -f "$plan"
mac_plan stable "$version" "$build" "$plan"
step_done

apple_uploads appstore "$build"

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
mac_release stable "$plan" "$notes" "$feed_notes" "$OUT"
if [ "$DRY_RUN" = 1 ]; then say "Dry run of Stable $version ($build) complete: nothing was changed."; else say "Stable $version ($build) shipped."; fi
