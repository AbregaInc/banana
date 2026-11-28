#!/bin/bash
# Check unreleased modules, the modules a build leaves out, Apple-silicon-only Mac apps, and
# required Watch slices.
#
#   tools/check-release.sh <path to .xcarchive, .app or .ipa folder>
#
# AI may ship in signed application channels. Email ships only in the dedicated direct Beta app.
# Verify resources and native implementation markers before exporting.
# Archives made in Xcode run this check from local-feature-resources.sh too.
set -e
target="${1:?usage: $0 <.xcarchive | .app | folder>}"
[ -e "$target" ] || { echo "No such path: $target"; exit 2; }

# Derive channel permissions from the actual bundle identity and feed.
ai_allowed=0
email_allowed=0
primary_apps=()
while IFS= read -r -d '' app; do primary_apps+=("$app"); done < <(find "$target" -type d -name '*.app' -prune -print0)
if [ "${#primary_apps[@]}" -eq 1 ]; then
  info="${primary_apps[0]}/Info.plist"
  [ -f "$info" ] || info="${primary_apps[0]}/Contents/Info.plist"
  channel=$(/usr/libexec/PlistBuddy -c 'Print :BananaReleaseChannel' "$info" 2>/dev/null || true)
  bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info" 2>/dev/null || true)
  primary=$(/usr/libexec/PlistBuddy -c 'Print :BananaPrimaryBundleIdentifier' "$info" 2>/dev/null || true)
  if [ -n "$primary" ]; then
    feed=$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$info" 2>/dev/null || true)
    if [ "$channel" = beta ] && [ "$bundle" = "$primary.beta" ] && [ "$feed" = 'https://bananatheapp.com/updates/mac-beta/appcast.xml' ]; then
      ai_allowed=1
      email_allowed=1
    elif [ "$bundle" = "$primary" ]; then
      case "$channel" in
        stable|testflight|appstore) ai_allowed=1 ;;
      esac
    fi
  fi
fi

if [ "$ai_allowed" -ne 1 ]; then
while IFS= read -r -d '' resource; do
  echo "Not for Apple: local-only feature resource in $resource"
  exit 1
done < <(find "$target" \( -name 'PiRuntime' -o -name 'MlxServe' -o -name 'pi-local-model-gemma.json' -o -name 'pi-local-model-nemotron.json' -o -name 'pi-agent.js' -o -name 'pi-bootstrap.js' -o -name 'pi-local-model.json' -o -name 'pi-runtime-manifest.json' -o -name 'pi-inference-worker.py' \) -print0)
fi

while IFS= read -r -d '' marker; do
  while IFS= read -r feature; do
    case "$feature" in
      AI) [ "$ai_allowed" -eq 1 ] || { echo "Unexpected AI marker"; exit 1; } ;;
      EMAIL) [ "$email_allowed" -eq 1 ] || { echo "Unexpected Email marker"; exit 1; } ;;
      *) echo "Unexpected feature marker"; exit 1 ;;
    esac
  done < "$marker"
done < <(find "$target" -name banana-local-features.txt -print0)

# The local feature build phase runs before runtime embedding. Check the sealed Mac
# archive for the exact inherited sandbox entitlements required by Apple.
if [[ "$target" == *.xcarchive && "${#primary_apps[@]}" -eq 1 && "${channel:-}" =~ ^(testflight|appstore)$ ]]; then
  for runtime in "${primary_apps[0]}/Contents/Resources/PiRuntime" "${primary_apps[0]}/Contents/Resources/MlxServe"; do
  if [ -d "$runtime" ]; then
    while IFS= read -r -d '' helper; do
      format=$(file -b "$helper")
      [[ "$format" == *Mach-O*executable* ]] || continue
      if ! codesign -d --entitlements :- "$helper" 2>/dev/null | python3 -c '
import plistlib, sys
try:
    entitlements = plistlib.loads(sys.stdin.buffer.read())
except (ValueError, plistlib.InvalidFileException):
    sys.exit(1)
expected = {"com.apple.security.app-sandbox", "com.apple.security.inherit"}
sys.exit(not isinstance(entitlements, dict) or set(entitlements) != expected
         or any(value is not True for value in entitlements.values()))
'; then
        echo "Missing sandbox inheritance on Mac inference helper ${helper##*/}"
        exit 1
      fi
    done < <(find "$runtime" -type f -perm -u+x -print0)
  fi
  done
fi

# Reproducible builds: Core ML's compiler writes a model's user-defined metadata in a different
# order on every build, so a model with more than one entry makes every build differ. Keep such
# provenance beside the model (docs/publication/voice-model-provenance.json does).
while IFS= read -r -d '' metadata; do
  entries=$(python3 -c 'import json,sys; print(max([len(m.get("userDefinedMetadata") or {}) for m in json.load(open(sys.argv[1]))] or [0]))' "$metadata")
  if [ "$entries" -gt 1 ]; then
    echo "Not reproducible: $entries user-defined metadata entries in ${metadata%/metadata.json}; at most one."
    exit 1
  fi
done < <(find "$target" -path '*.mlmodelc/metadata.json' -print0)

# Check nested apps and extensions before export. A global arm64 override also affects
# Watch targets, which still need arm64_32 when supporting watchOS versions before 27.
# Native Mac applications are Apple-silicon-only, including with command-line overrides.
while IFS= read -r -d '' app; do
  flat_info="$app/Info.plist"
  if [ -f "$flat_info" ]; then
    platform=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleSupportedPlatforms:0' "$flat_info" 2>/dev/null || true)
    if [ "$platform" = "WatchOS" ]; then
      executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$flat_info")
      architectures=$(xcrun lipo -archs "$app/$executable")
      minimum=$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$flat_info")
      required="arm64"
      if [ "${minimum%%.*}" -lt 27 ]; then required="$required arm64_32"; fi
      for architecture in $required; do
        case " $architectures " in
          *" $architecture "*) ;;
          *) echo "Not for Apple: Watch bundle requires $architecture, found $architectures in $app"; exit 1 ;;
        esac
      done
    fi
  fi
  info="$app/Contents/Info.plist"
  [ -f "$info" ] || continue   # iOS and Watch apps have a flat bundle layout.
  # Sparkle's upstream updater helper is universal; the first-party Mac app stays arm64.
  bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info")
  case "$bundle_id" in org.sparkle-project.Sparkle.Updater) continue ;; esac
  executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$info")
  binary="$app/Contents/MacOS/$executable"
  architectures=$(xcrun lipo -archs "$binary")
  if [ "$architectures" != "arm64" ]; then
    echo "Not for Apple: Mac app must contain only arm64, found $architectures in $binary"
    exit 1
  fi
done < <(find "$target" -type d \( -name '*.app' -o -name '*.appex' \) -print0)

# What only an unreleased build carries.
patterns=''
if [ "$ai_allowed" -ne 1 ]; then
patterns="banana-local-ai-built-in
AppleRuntimeHost
AssistantStore"
fi
if [ "$email_allowed" -ne 1 ]; then
patterns="$patterns
banana-unreleased-modules-built-in
gmail.googleapis.com
https://www.googleapis.com/auth/gmail
https://www.googleapis.com/auth/contacts
https://mail.google.com/"
fi

found=0
checked=0
# Every Mach-O file in the bundle: the app, its dylibs, the Watch app, the widgets.
while IFS= read -r -d '' file; do
  file "$file" | grep -q "Mach-O" || continue
  checked=$((checked + 1))
  # These weak Foundation imports crash on the review's early 27.2 runtime.
  # Check every image, including dependencies and embedded extension executables.
  imports=$(xcrun nm -u "$file" 2>/dev/null)
  if grep -Eq '_\$s10Foundation4DateV2(ge|le)oiySbAC_ACtFZ' <<< "$imports"; then
    echo "Not for Apple: runtime-unsafe Foundation Date comparison import in $file"
    exit 1
  fi
  echo "$patterns" | while IFS= read -r words; do
    [ -n "$words" ] || continue
    if LC_ALL=C grep -a -q -F "$words" "$file"; then
      echo "UNRELEASED: \"$words\" in $file"
      exit 1
    fi
  done || found=1
done < <(find "$target" -type f \( -perm -u+x -o -name "*.dylib" \) -print0 2>/dev/null)

if [ "$checked" -eq 0 ]; then
  echo "No executables found under $target"
  exit 2
fi
if [ "$found" -ne 0 ]; then
  echo "Not for Apple: this build has unreleased modules in it. Email requires the dedicated direct Beta identity and feed."
  exit 1
fi
echo "OK: release checks passed for $checked executable(s) under $target"

# The modules the app's BananaModules leaves out: none of their code, frameworks, entitlements,
# Info.plist keys, background modes, task identifiers, URL schemes or embedded targets
# (Config/Modules.json). The App Store app leaves out every module but those
# BANANA_APP_STORE_MODULES lists; Stable leaves out Email.
python3 "$(dirname "$0")/modules/modules.py" check "$target"
