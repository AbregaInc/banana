#!/bin/bash
set -uo pipefail
SELF="$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")"; ARGS=("$@")
cd "$(dirname "$0")/.."
. tools/release/lib.sh

usage() {
  cat <<'USAGE'
Usage: tools/preflight.sh [--channel beta|stable|appstore] [--testflight] [--ios] [--reuse]
       [--build N] [--version V] [--skip step,step] [--package CMD] [--allow-dirty] [--dry-run] [test classes...]
Beta checks the direct Mac app. Add --ios for the iOS device app, --testflight for the iOS TestFlight archive with Watch.
A full Beta pass is recorded for its source; --reuse accepts that record and runs nothing.
Each passed test step is recorded for its source too, so a rerun of the same source repeats only what failed.
--package runs CMD as soon as the direct Mac app passes its check, beside everything else; its result does not decide the preflight.
Stable checks both App Store archives, Mac launch evidence and the direct Mac app.
Appstore runs the Stable checks for Apple distribution only.
USAGE
}

channel=beta testflight=0 ios=0 reuse=0 skip="" allow_dirty=0 build="" version="" package="" tests=()
while [ $# -gt 0 ]; do
  case "$1" in
    --channel) channel=$2; shift 2 ;;
    --testflight) testflight=1; shift ;;
    --ios) ios=1; shift ;;
    --reuse) reuse=1; shift ;;
    --build) build=$2; shift 2 ;;
    --version) version=$2; shift 2 ;;
    --skip) skip=",$2,"; shift 2 ;;
    --package) package=$2; shift 2 ;;
    --allow-dirty) allow_dirty=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) tests+=("$1"); shift ;;
  esac
done
[ "$channel" = beta ] || [ "$channel" = stable ] || [ "$channel" = appstore ] || die "--channel beta|stable|appstore"
[ "$channel" = beta ] || [ "$testflight" = 0 ] || die "--testflight requires the beta channel"
build=${build:-$(next_build)}
if [ "$channel" = beta ]; then version=${version:-$(last_release_version)}; fi
version=${version:-$(project_setting MARKETING_VERSION)}
export BANANA_TESTFLIGHT_VERSION="$version"
recordable=0
if [ "$channel" = beta ] && [ "$testflight" = 0 ] && [ -z "$skip" ] && [ "$allow_dirty" = 0 ] &&
   [ ${#tests[@]} -eq 0 ] && [ "$DRY_RUN" != 1 ]; then recordable=1; fi
filtered=${#tests[@]}
[ ${#tests[@]} -gt 0 ] || tests=(BananaTests)
if [ "$recordable" = 1 ] && [ "$reuse" = 1 ] && require_clean_tree > /dev/null; then
  record=$(preflight_record "$channel")
  if [ -f "$record" ] && { [ "$ios" = 0 ] || grep -q '^ios=1$' "$record"; }; then
    say "preflight: $channel checks already passed for this source ($(sed -n 's/^at=//p' "$record"), commit $(sed -n 's/^commit=//p' "$record" | cut -c1-8))"
    exit 0
  fi
fi

if [ "$DRY_RUN" != 1 ] && [ "${BANANA_NO_LOCK:-0}" != 1 ] && [ -x tools/agents/xcode-lock.sh ] &&
   [[ ":${BANANA_LOCKS_HELD:-}:" != *":build:"* ]] && [[ ":${BANANA_LOCKS_HELD:-}:" != *":release:"* ]]; then
  exec tools/agents/xcode-lock.sh -l build bash "$SELF" ${ARGS[@]+"${ARGS[@]}"}
fi
PREFLIGHT_START=$(date +%s)

OUT=${PREFLIGHT_OUT:-.build/preflight}
if [ "$DRY_RUN" != 1 ]; then
  mkdir -p "$OUT" || die "cannot create the preflight directory"
  OUT=$(cd "$OUT" && pwd -P) || die "cannot open the preflight directory"
fi
failed=0
records=""
if [ "$DRY_RUN" != 1 ] && [ "$allow_dirty" = 0 ] && [ "$filtered" = 0 ] && require_clean_tree > /dev/null; then
  records="$PREFLIGHT_RECORDS/checks-$(source_fingerprint)"
fi
REUSABLE=" tools-tests unit unit-optimized service "
passed_before() { [ -n "$records" ] && [[ "$REUSABLE" == *" $1 "* ]] && [ -f "$records/$1" ]; }
remember() {
  [ -n "$records" ] && [[ "$REUSABLE" == *" $1 "* ]] || return 0
  mkdir -p "$records" && date '+%Y-%m-%d %H:%M' > "$records/$1"
}
skipped() { [[ "$skip" == *",$1,"* ]] && { SUMMARY+=("$(printf '%-34s %-6s' "$1" skip)"); return 0; }; return 1; }
check() {  # check NAME CMD...: one step, recorded pass/FAIL, never stops the run
  local name=$1; shift
  skipped "$name" && return 0
  if passed_before "$name"; then
    say "  $name passed for this source at $(cat "$records/$name"); not run again"
    SUMMARY+=("$(printf '%-34s %-6s' "$name" passed)")
    return 0
  fi
  step "$name"
  [ "$DRY_RUN" = 1 ] || : > "$STEP_LOG" || die "cannot write $STEP_LOG"
  if "$@"; then step_done ok; remember "$name"; else step_done FAIL; failed=1; fi
}

say "preflight: $channel, build $build, version $version, $(git rev-parse --short HEAD) on $(git branch --show-current), BUILD_JOBS=$BUILD_JOBS"

clean_tree() {
  [ "$DRY_RUN" = 1 ] && { say "  would check git status is empty"; return 0; }
  require_clean_tree && return 0
  [ "$allow_dirty" = 1 ] && { say "  continuing (--allow-dirty); a rollout refuses this tree"; return 0; }
  return 1
}
LANES=() LANE_PID=""
lane() {  # lane TAG FUNCTION: runs FUNCTION's checks beside the other lanes and shows its output when it ends
  local tag=$1; shift
  if [ "$DRY_RUN" = 1 ]; then STEP_TAG=$tag; "$@"; STEP_TAG=; return; fi
  ( STEP_TAG=$tag SUMMARY=() failed=0
    "$@" > "$OUT/lane-$tag.out" 2>&1
    { [ ${#SUMMARY[@]} -eq 0 ] || printf '%s\n' "${SUMMARY[@]}"; } > "$OUT/lane-$tag.summary"
    printf '%s %s\n' "$failed" "$STEP_NO" > "$OUT/lane-$tag.result" ) &
  LANE_PID=$!
  LANES+=("$tag:$LANE_PID")
}
join_lanes() {  # join_lanes [TAG]: waits for every lane, or leaves TAG running
  local entry tag line result last=$STEP_NO running=()
  for entry in ${LANES[@]+"${LANES[@]}"}; do
    tag=${entry%%:*}
    if [ "$tag" = "${1:-}" ]; then running+=("$entry"); continue; fi
    wait "${entry##*:}"
    cat "$OUT/lane-$tag.out" 2>/dev/null
    while IFS= read -r line; do SUMMARY+=("$line"); done < "$OUT/lane-$tag.summary"
    result=$(cat "$OUT/lane-$tag.result" 2>/dev/null)
    [ "${result%% *}" = 0 ] || failed=1
    [ "${result##* }" -gt "$last" ] 2>/dev/null && last=${result##* }
    rm -f "$OUT/lane-$tag.out" "$OUT/lane-$tag.summary" "$OUT/lane-$tag.result"
  done
  LANES=(${running[@]+"${running[@]}"}) STEP_NO=$last
}
stop_lanes() {
  local entry
  for entry in ${LANES[@]+"${LANES[@]}"}; do pkill -TERM -P "${entry##*:}" 2>/dev/null; kill "${entry##*:}" 2>/dev/null; done
}
trap 'stop_lanes; exit 130' INT TERM

check clean-tree clean_tree
check xcodegen run xcodegen generate
[ "$failed" = 1 ] || export BANANA_PROJECT_GENERATED=1

tools_lane() { check tools-tests run python3 -m unittest discover -s tools/tests; }

ios_beta_lane() { check ios-beta build_ios_beta "$build" "$version"; }

testflight_lane() {
  check ios-testflight run tools/testflight.sh ios "$build" check beta
  [ -n "$package" ] && [ "$failed" = 0 ] || return 0
  check ios-testflight-export run tools/testflight.sh ios "$build" prepare beta
}

MAC_CHECKED="$OUT/mac-direct.result"
mac_direct_checked() { [ "$DRY_RUN" = 1 ] || printf '%s\n' "$failed" > "$MAC_CHECKED"; }

apple_lane() {
  if [ "$channel" = beta ]; then
    check mac-beta check_mac_direct beta "$build" "$version"
    mac_direct_checked
  else
    check ios-appstore run tools/testflight.sh ios "$build" check appstore
    check mac-appstore run tools/testflight.sh mac "$build" check appstore
    mac_launch_evidence() {
      local candidate=".build/mac-appstore/Banana-$build.xcarchive"
      [ -d "$candidate" ] || candidate=".build/mac-appstore-check/Banana-$build.xcarchive"
      run python3 tools/mac-release-tests.py verify "$candidate"
    }
    check mac-appstore-launch mac_launch_evidence
    if [ "$channel" = stable ]; then
      check mac-stable check_mac_direct stable "$build" "$version"
      mac_direct_checked
    fi
  fi
}

unit_build() {  # unit_build CONFIGURATION SCHEME DERIVED_DATA
  run banana_xcode build-for-testing -project Banana.xcodeproj -scheme "$2" -configuration "$1" \
    -destination 'generic/platform=iOS Simulator' ONLY_ACTIVE_ARCH=YES ARCHS=arm64 -derivedDataPath "$3"
}
unit_run() {  # unit_run CONFIGURATION SCHEME DERIVED_DATA
  local config=$1 scheme=$2 derived=$3 only=() t
  for t in "${tests[@]}"; do
    case "$t" in BananaTests|BananaTests/*) only+=("-only-testing:$t") ;; *) only+=("-only-testing:BananaTests/$t") ;; esac
  done
  local booted=1
  [ "$DRY_RUN" = 1 ] || xcrun simctl list devices booted | grep -q "$BANANA_SIM_PHONE" || booted=0
  local result="$OUT/unit-$config-$(date +%Y%m%d-%H%M%S).xcresult" quiet=()
  if [ "$config" = Release ] && [[ ":${BANANA_LOCKS_HELD:-}:" == *":release:"* ]] &&
     [[ ":${BANANA_LOCKS_HELD:-}:" != *":build:"* ]]; then
    quiet=(env BANANA_RELEASE_QUIET=1 tools/agents/xcode-lock.sh -l build)
  fi
  [ "$DRY_RUN" = 1 ] || rm -rf "$OUT/simulator-$config"
  run ${quiet[@]+"${quiet[@]}"} tools/simulator-run.sh phone "${BANANA_SIM_MODE:-slim}" "$OUT/simulator-$config" -- xcodebuild test-without-building -project Banana.xcodeproj \
    -scheme "$scheme" -configuration "$config" -destination "platform=iOS Simulator,id=$BANANA_SIM_PHONE" \
    -derivedDataPath "$derived" -resultBundlePath "$result" -collect-test-diagnostics never "${only[@]}" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 120 -maximum-test-execution-time-allowance 300
  local rc=$?
  [ "$booted" = 1 ] || [ "$DRY_RUN" = 1 ] || xcrun simctl shutdown "$BANANA_SIM_PHONE" 2>/dev/null
  if [ "$DRY_RUN" != 1 ] && [ -d "$result" ]; then
    xcrun xcresulttool get test-results summary --path "$result" 2>/dev/null | python3 -c '
import json, sys
d = json.load(sys.stdin)
for f in d.get("testFailures", [])[:15]:
    print("    FAILED", f.get("testIdentifierString") or f.get("testName"), "|", " ".join(f.get("failureText", "").split())[:200])
print("    %s passed, %s failed, %s skipped" % (d.get("passedTests"), d.get("failedTests"), d.get("skippedTests")))'
  fi
  return $rc
}
unit_build_lane() {
  [[ "$skip" == *",unit,"* ]] || passed_before unit || check unit-build unit_build Debug Banana .build/sim
  [ "$failed" = 0 ] || return 0
  check unit unit_run Debug Banana .build/sim
}
optimized_build_lane() {
  [[ "$skip" == *",unit-optimized,"* ]] || passed_before unit-optimized ||
    check unit-optimized-build unit_build Release BananaModelTests .build/sim-release
}
package_lane() {
  if [ "$DRY_RUN" != 1 ]; then
    until [ -f "$MAC_CHECKED" ]; do kill -0 "$1" 2>/dev/null || return 0; sleep 1; done
    [ "$(cat "$MAC_CHECKED")" = 0 ] || return 0
  fi
  step package
  if [ "$DRY_RUN" = 1 ]; then DRY_RUN=1 bash -c "$package"; step_done; return; fi
  if DRY_RUN=0 bash -c "$package" > "$STEP_LOG" 2>&1; then step_done ok; else step_done FAIL; say "  package step failed; see $STEP_LOG"; fi
}

say "  building side by side: tools tests, $channel builds, Debug and optimized unit builds; the Debug unit tests start once their build is done, the optimized ones then run alone"
lane a tools_lane
if [ "$channel" = beta ] && [ "$ios" = 1 ]; then lane e ios_beta_lane; fi
if [ "$testflight" = 1 ]; then lane t testflight_lane; fi
rm -f "$MAC_CHECKED" 2>/dev/null
lane b apple_lane
if [ -n "$package" ]; then
  say "  packaging once the Mac app is checked, beside the other builds and the tests"
  lane p package_lane "$LANE_PID"
fi
lane c unit_build_lane
lane d optimized_build_lane
join_lanes p
check unit-optimized unit_run Release BananaModelTests .build/sim-release

service_tests() {
  local tag
  tag=$(last_release_tag)
  if [ -n "$tag" ] && git diff --quiet "$tag" HEAD -- Service/; then
    say "  Service/ unchanged since $tag"
    return 0
  fi
  say "  Service/ changed since ${tag:-the first release}"
  [ -d Service/node_modules ] || (cd Service && run npm ci) || return 1
  (cd Service && run npm test)
}
check service service_tests
join_lanes
rm -f "$MAC_CHECKED"

summary
if [ "$DRY_RUN" = 1 ]; then say "PREFLIGHT DRY RUN: nothing was built"
elif [ "$failed" = 0 ]; then
  if [ "$recordable" = 1 ]; then
    record=$(preflight_record "$channel")
    mkdir -p "$(dirname "$record")" &&
      printf 'commit=%s\nios=%s\nat=%s\n' "$(git rev-parse HEAD)" "$ios" "$(date '+%Y-%m-%d %H:%M')" > "$record"
  fi
  say "PREFLIGHT PASSED in $(( ($(date +%s) - PREFLIGHT_START) / 60 ))m  (logs: $OUT)"
else say "PREFLIGHT FAILED  (logs: $OUT)"; fi
exit $failed
