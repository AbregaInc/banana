#!/bin/zsh
set -u
self=${0:A}
cd "$(dirname "$0")/.."
. tools/config.sh || exit 1

device="${1:-phone}"; [ $# -gt 0 ] && shift
scheme="${SCHEME:-Banana}"
test_config="${UI_CONFIG:-Debug}"
test_target="${UI_TEST_TARGET:-BananaUITests}"
physical="${PHYSICAL_DEVICE:-}"
case "$device" in
  phone) udid=$BANANA_SIM_PHONE;;
  pad)   udid=$BANANA_SIM_PAD;;
  *) echo "usage: $0 [phone|pad] [timing | Class[/test] ...]"; exit 1;;
esac
udid="${SIMULATOR_UDID:-$udid}"
if [ -n "$physical" ]; then
  [ "$scheme" = BananaPi ] && [ "$test_config" = PiDevelopment ] && [ "$test_target" = BananaAgentUITests ] || { echo "Physical UI tests require isolated BananaPi / PiDevelopment / BananaAgentUITests"; exit 1; }
  udid="$physical"
fi

timing=(${(f)"$(grep -hoE 'func test[A-Za-z0-9]*(Performance|Sustained|Responsive|DoesNotChain|RepeatedPagingPreservesExactTimePosition|AdjacentPageUsesCacheThenBackfillsWithoutJumping)[A-Za-z0-9]*' BananaUITests/VerifyTimelineUITest.swift | sed 's/func //')"})
workers="${WORKERS:-1}"
packages=()
if [ -n "${SOURCE_PACKAGES_DIR:-}" ]; then
  packages=(-clonedSourcePackagesDirPath "$SOURCE_PACKAGES_DIR" -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates)
fi
[ -n "$physical" ] && workers=1
only=(); skip=()
if [ "${1:-}" = timing ]; then
  workers=1
  for t in $timing; do only+=(-only-testing:$test_target/VerifyTimelineUITest/$t); done
elif [ $# -gt 0 ]; then
  for t in "$@"; do only+=(-only-testing:$test_target/$t); done
else
  only=(-only-testing:$test_target)
  for t in $timing; do skip+=(-skip-testing:$test_target/VerifyTimelineUITest/$t); done
fi

free_gb=$(( ($(vm_stat | awk '/Pages free|Pages inactive|Pages speculative/ {gsub("\\.",""); n+=$NF} END {print n}') * $(sysctl -n hw.pagesize)) / 1073741824 ))
if [ "$free_gb" -lt $(( workers * 4 )) ]; then
  echo "note: about ${free_gb} GB of memory is free; $workers simulators want $(( workers * 4 )). Expect timeouts, or free some memory first."
fi

log="${LOG:-.build/ui-tests-$device.log}"; mkdir -p .build
platform_key=simulator
[ -n "$physical" ] && platform_key=device
stamp=".build/sim/.ui-$scheme-$test_config-$platform_key"
if [ -z "${UI_TESTS_RUN:-}" ] && { [ ! -f "$stamp" ] || [ project.yml -nt "$stamp" ] ||
   [ -n "$(find Banana BananaTests BananaUITests Shared -type f -newer "$stamp" 2>/dev/null | head -1)" ]; }; then
  echo "building…"
  xcodegen generate > .build/ui-tests-generate.log 2>&1 || { cat .build/ui-tests-generate.log; exit 1; }
  build_destination='generic/platform=iOS Simulator'
  arch=(ARCHS=arm64)
  [ -n "$physical" ] && { build_destination="platform=iOS,id=$udid"; arch=(); }
  banana_xcode build-for-testing -project Banana.xcodeproj -scheme "$scheme" -configuration "$test_config" -destination "$build_destination" \
    -allowProvisioningUpdates ONLY_ACTIVE_ARCH=YES "${arch[@]}" -derivedDataPath .build/sim "${packages[@]}" > .build/ui-tests-build.log 2>&1 || { grep -E ' error: ' .build/ui-tests-build.log | head; echo "build failed: .build/ui-tests-build.log"; exit 1; }
  touch "$stamp"
fi

sim_lock="sim-$device"
[ -n "$physical" ] && sim_lock="device-$udid"
if [[ ":${BANANA_LOCKS_HELD:-}:" != *":$sim_lock:"* ]]; then
  UI_TESTS_RUN=1 exec tools/agents/xcode-lock.sh -l "$sim_lock" -d .build/sim zsh "$self" "$device" "$@"
fi

if [ -z "$physical" ]; then
  if [ -n "${FRESH:-}" ]; then
    xcrun simctl shutdown "$udid" 2>/dev/null
    xcrun simctl erase "$udid"
  fi
  sim_mode="${BANANA_SIM_MODE:-slim}"
  [ "$workers" -le 1 ] || sim_mode=stock
  sim_evidence="${SIMULATOR_EVIDENCE:-.build/simulator-runs/$device-$(date +%Y%m%d-%H%M%S)-$$}"
  SIMULATOR_UDID="$udid" tools/simulator-run.sh "$device" "$sim_mode" "$sim_evidence" || exit $?
  echo "Simulator: $sim_mode ($sim_evidence)"
  for app in ${(f)"$(xcrun simctl listapps "$udid" 2>/dev/null | plutil -convert json -o - - 2>/dev/null |
      python3 -c 'import json,sys; [print(k) for k,v in json.load(sys.stdin).items() if v.get("ApplicationType")=="User"]' 2>/dev/null)"}; do
    xcrun simctl privacy "$udid" reset all "$app" 2>/dev/null
    xcrun simctl uninstall "$udid" "$app" 2>/dev/null
  done
  xcrun simctl keychain "$udid" reset 2>/dev/null
fi
parallel=(-parallel-testing-enabled NO)
[ "$workers" -gt 1 ] && parallel=(-parallel-testing-enabled YES -parallel-testing-worker-count "$workers")
started=$(date +%s)
mkdir -p .build/ui-results
result="$PWD/.build/ui-results/${device}-$(date +%Y%m%d-%H%M%S).xcresult"
test_destination="platform=iOS Simulator,id=$udid"
[ -n "$physical" ] && test_destination="platform=iOS,id=$udid"
xcodebuild test-without-building -collect-test-diagnostics never -project Banana.xcodeproj -scheme "$scheme" -configuration "$test_config" \
  -destination "$test_destination" -derivedDataPath .build/sim "${packages[@]}" -resultBundlePath "$result" "${only[@]}" "${skip[@]}" "${parallel[@]}" \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 150 -maximum-test-execution-time-allowance 300 \
  > "$log" 2>&1 &
runner=$!
hard_limit="${UI_HARD_TIMEOUT:-300}"
case_started=$started
last_case=""
watchdog_failed=0
finished_at=0
while kill -0 $runner 2>/dev/null; do
  if LC_ALL=C grep -aqE '\*\* TEST (SUCCEEDED|FAILED|EXECUTE FAILED) \*\*|Testing failed:' "$log"; then
    [ "$finished_at" -ne 0 ] || finished_at=$(date +%s)
    if [ $(( $(date +%s) - finished_at )) -gt 60 ]; then
      echo "FAILED: Xcode did not exit after result finalization grace period" | tee -a "$log"
      watchdog_failed=1
      kill $runner 2>/dev/null
      break
    fi
  fi
  latest_case=$(LC_ALL=C grep -a 'Test Case .*started\.' "$log" | tail -1)
  if [ "$latest_case" != "$last_case" ]; then
    last_case="$latest_case"
    case_started=$(date +%s)
  fi
  if [ "$finished_at" -eq 0 ] && [ "$workers" -eq 1 ] && [ $(( $(date +%s) - case_started )) -gt "$hard_limit" ]; then
    echo "FAILED: UI runner exceeded ${hard_limit}s: ${last_case:-runner startup}" | tee -a "$log"
    watchdog_failed=1
    kill $runner 2>/dev/null
    sleep 2
    kill -KILL $runner 2>/dev/null
    break
  fi
  sleep 2
done
if [ -z "$physical" ]; then
  [ "$workers" -gt 1 ] && xcrun simctl --set testing shutdown all 2>/dev/null
  mark="${TMPDIR:-/tmp}/banana-ui-sim-$udid"; date +%s > "$mark"; stamp_now=$(cat "$mark")
  ( sleep "${UI_IDLE_SHUTDOWN:-1800}"
    env -u BANANA_LOCKS_HELD tools/agents/xcode-lock.sh -l "$sim_lock" zsh -c \
      '[ "$(cat "$1" 2>/dev/null)" = "$2" ] && ! pgrep -f "xcodebuild.*$3" > /dev/null && xcrun simctl shutdown "$3"' \
      _ "$mark" "$stamp_now" "$udid" 2>/dev/null ) > /dev/null 2>&1 &!
fi

xcrun xcresulttool get test-results summary --path "$result" 2>/dev/null | python3 -c '
import json, sys
d = json.load(sys.stdin)
for f in d.get("testFailures", []):
    print("FAILED", f.get("targetName", ""), f.get("testIdentifierString") or f.get("testName"), "|", " ".join(f.get("failureText", "").split())[:300])
print("%s: %s passed, %s failed, %s skipped" % (sys.argv[1], d.get("passedTests"), d.get("failedTests"), d.get("skippedTests")))
sys.exit(0 if d.get("failedTests") == 0 and d.get("passedTests", 0) > 0 else 1)' "$device"
ok=$?
[ "$watchdog_failed" -eq 1 ] && ok=1
echo "took $(( ($(date +%s) - started) / 60 )) min $(( ($(date +%s) - started) % 60 )) s  (log: $log, results: $result)"
exit $ok
