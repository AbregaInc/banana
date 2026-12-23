#!/bin/bash
set -e
target="${1:?usage: $0 <.xcarchive | .app | folder>}"
[ -e "$target" ] || { echo "No such path: $target"; exit 2; }

ai_allowed=0
email_allowed=0
whatsapp_allowed=0
voice_allowed=0
primary_apps=()
while IFS= read -r -d '' app; do primary_apps+=("$app"); done < <(find "$target" -type d -name '*.app' -prune -print0)
while IFS= read -r -d '' info; do
  if [ "$(/usr/libexec/PlistBuddy -c 'Print :BananaReleaseChannel' "$info" 2>/dev/null || true)" = owner ]; then
    echo "Not for Apple: owner device build in ${info%/Info.plist}"
    exit 1
  fi
done < <(find "$target" -name Info.plist -print0)
if [ "${#primary_apps[@]}" -eq 1 ]; then
  info="${primary_apps[0]}/Info.plist"
  [ -f "$info" ] || info="${primary_apps[0]}/Contents/Info.plist"
  channel=$(/usr/libexec/PlistBuddy -c 'Print :BananaReleaseChannel' "$info" 2>/dev/null || true)
  bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info" 2>/dev/null || true)
  primary=$(/usr/libexec/PlistBuddy -c 'Print :BananaPrimaryBundleIdentifier' "$info" 2>/dev/null || true)
  if [ -n "$primary" ]; then
    feed=$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$info" 2>/dev/null || true)
    if { [ "$bundle" = "$primary.beta" ] && [ "$channel:$feed" = 'beta:https://bananatheapp.com/updates/mac-beta/appcast.xml' ]; } ||
       { [ "$bundle" = "$primary" ] && [ "$channel:$feed" = testflight: ] && [ -f "${primary_apps[0]}/Info.plist" ]; }; then
      ai_allowed=1
      email_allowed=1
      whatsapp_allowed=1
      voice_allowed=1
    elif [ "$bundle" = "$primary" ]; then
      case "$channel" in
        stable|appstore)
          ai_allowed=1
          modules=$(/usr/libexec/PlistBuddy -c 'Print :BananaModules' "$info" 2>/dev/null || true)
          service=$(/usr/libexec/PlistBuddy -c 'Print :BananaServiceHost' "$info" 2>/dev/null || true)
          if [ "$modules" = BANANA_MODULE_EMAIL ] && [ "$service" = api.bananatheapp.com ]; then
            email_allowed=1
          fi
          ;;
      esac
    fi
  fi
fi

if [ "$ai_allowed" -ne 1 ]; then
while IFS= read -r -d '' resource; do
  echo "Not for Apple: local-only feature resource in $resource"
  exit 1
done < <(find "$target" \( -name 'PiRuntime' -o -name 'MlxServe' -o -name 'pi-local-model-gemma.json' -o -name 'pi-local-model-nemotron.json' -o -name 'pi-agent.js' -o -name 'pi-bootstrap.js' -o -name 'pi-local-model.json' -o -name 'pi-runtime-manifest.json' -o -name 'pi-inference-worker.py' -o -name 'pi-voice-trainer.py' \) -print0)
fi

if [ "$whatsapp_allowed" -ne 1 ]; then
while IFS= read -r -d '' resource; do
  echo "Not for Apple: Beta-only WhatsApp resource in $resource"
  exit 1
done < <(find "$target" \( -name 'wacli' -o -name 'wacli-LICENSE' -o -name 'import-desktop-text.py' \) -print0)
fi

if [ "$voice_allowed" -ne 1 ]; then
while IFS= read -r -d '' resource; do
  echo "Not for Apple: Beta-only Voice resource in $resource"
  exit 1
done < <(find "$target" -name 'dictation-model.json' -print0)
fi

while IFS= read -r -d '' marker; do
  while IFS= read -r feature; do
    case "$feature" in
      AI) [ "$ai_allowed" -eq 1 ] || { echo "Unexpected AI marker"; exit 1; } ;;
      EMAIL) [ "$email_allowed" -eq 1 ] || { echo "Unexpected Email marker"; exit 1; } ;;
      WHATSAPP) [ "$whatsapp_allowed" -eq 1 ] || { echo "Unexpected WhatsApp marker"; exit 1; } ;;
      VOICE) [ "$voice_allowed" -eq 1 ] || { echo "Unexpected Voice marker"; exit 1; } ;;
      *) echo "Unexpected feature marker"; exit 1 ;;
    esac
  done < "$marker"
done < <(find "$target" -name banana-local-features.txt -print0)

if [[ "$target" == *.xcarchive && "${#primary_apps[@]}" -eq 1 && "${channel:-}" =~ ^(testflight|appstore)$ ]]; then
  contents="${primary_apps[0]}/Contents"
  for runtime in "$contents/Resources/PiRuntime" "$contents/Resources/MlxServe" "$contents/Helpers/wacli"; do
  if [ -e "$runtime" ]; then
    while IFS= read -r -d '' helper; do
      format=$(file -b "$helper")
      if [[ "$helper" == "$contents/Helpers/wacli" && "$format" != *Mach-O*executable* ]]; then
        echo "Invalid WhatsApp helper executable"
        exit 1
      fi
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
        echo "Missing sandbox inheritance on Mac helper ${helper##*/}"
        exit 1
      fi
    done < <(find "$runtime" -type f -perm -u+x -print0)
  fi
  done
fi

while IFS= read -r -d '' metadata; do
  entries=$(python3 -c 'import json,sys; print(max([len(m.get("userDefinedMetadata") or {}) for m in json.load(open(sys.argv[1]))] or [0]))' "$metadata")
  if [ "$entries" -gt 1 ]; then
    echo "Not reproducible: $entries user-defined metadata entries in ${metadata%/metadata.json}; at most one."
    exit 1
  fi
done < <(find "$target" -path '*.mlmodelc/metadata.json' -print0)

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
if [ "$whatsapp_allowed" -ne 1 ]; then
patterns="$patterns
MacWhatsAppAccount
WhatsAppModule
WhatsAppInbox"
fi
if [ "$voice_allowed" -ne 1 ]; then
patterns="$patterns
SystemDictationController
VoiceSession
VoiceCapture
MacMeetingMonitor
MeetingNeuralAEC"
fi

found=0
checked=0
while IFS= read -r -d '' file; do
  file "$file" | grep -q "Mach-O" || continue
  checked=$((checked + 1))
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
  echo "This build contains features outside the allowed distribution channel."
  exit 1
fi
echo "OK: release checks passed for $checked executable(s) under $target"

python3 "$(dirname "$0")/modules/modules.py" check "$target"
