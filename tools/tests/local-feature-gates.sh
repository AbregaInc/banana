#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/Public.app/Contents/MacOS"
export SCRATCH="$scratch"
python3 - <<'PYTEST'
import os,pathlib,plistlib
app=pathlib.Path(os.environ['SCRATCH'])/'Public.app'
(app/'Contents/Info.plist').write_bytes(plistlib.dumps(dict(CFBundleExecutable='probe',CFBundleIdentifier='org.example.banana',BananaModules='')))
PYTEST
export SRCROOT="$root" TARGET_BUILD_DIR="$scratch/Public.app" UNLOCALIZED_RESOURCES_FOLDER_PATH=Contents/Resources
export BANANA_LOCAL_AI=invalid BANANA_LOCAL_EMAIL=NO ACTION=build
if tools/local-feature-resources.sh > "$scratch/invalid.log" 2>&1; then echo 'Invalid flag accepted'; exit 1; fi
export BANANA_LOCAL_AI=YES
tools/local-feature-resources.sh
[ -f "$scratch/Public.app/Contents/Resources/pi-agent.js" ]
grep -qx AI "$scratch/Public.app/Contents/Resources/banana-local-features.txt"
if tools/check-release.sh "$scratch" > "$scratch/check.log" 2>&1; then echo 'AI resource accepted'; exit 1; fi
mkdir -p "$scratch/Public.app/Contents/Resources/PiRuntime"
echo stale > "$scratch/Public.app/Contents/Resources/PiRuntime/stale"
export BANANA_LOCAL_AI=NO BANANA_LOCAL_EMAIL=YES
tools/local-feature-resources.sh
[ ! -e "$scratch/Public.app/Contents/Resources/pi-agent.js" ]
[ ! -e "$scratch/Public.app/Contents/Resources/PiRuntime" ]
grep -qx EMAIL "$scratch/Public.app/Contents/Resources/banana-local-features.txt"
if tools/check-release.sh "$scratch" > "$scratch/check.log" 2>&1; then echo 'Email marker accepted'; exit 1; fi
export BANANA_LOCAL_AI=NO BANANA_LOCAL_EMAIL=NO BANANA_MODULES=BANANA_FEATURE_WHATSAPP
tools/local-feature-resources.sh
grep -qx WHATSAPP "$scratch/Public.app/Contents/Resources/banana-local-features.txt"
if tools/check-release.sh "$scratch" > "$scratch/check.log" 2>&1; then echo 'WhatsApp marker accepted'; exit 1; fi
echo '{}' > "$scratch/Public.app/Contents/Resources/dictation-model.json"
export BANANA_MODULES=BANANA_FEATURE_VOICE
tools/local-feature-resources.sh
grep -qx VOICE "$scratch/Public.app/Contents/Resources/banana-local-features.txt"
if tools/check-release.sh "$scratch" > "$scratch/check.log" 2>&1; then echo 'Voice marker accepted'; exit 1; fi
export BANANA_MODULES=BANANA_FEATURE_WHATSAPP
export ACTION=build
tools/local-feature-resources.sh
[ ! -e "$scratch/Public.app/Contents/Resources/dictation-model.json" ]
export ACTION=install
if tools/local-feature-resources.sh > "$scratch/whatsapp-archive.log" 2>&1; then echo 'Local WhatsApp archive accepted'; exit 1; fi
export BANANA_MODULES=BANANA_FEATURE_VOICE
if tools/local-feature-resources.sh > "$scratch/voice-archive.log" 2>&1; then echo 'Local Voice archive accepted'; exit 1; fi
unset BANANA_MODULES
export BANANA_LOCAL_EMAIL=YES
if tools/local-feature-resources.sh > "$scratch/archive.log" 2>&1; then echo 'Local feature archive accepted'; exit 1; fi
export BANANA_BUNDLE_ID=org.example.banana
if BANANA_MODULES=BANANA_FEATURE_WHATSAPP BANANA_RELEASE_CHANNEL=testflight PRODUCT_BUNDLE_IDENTIFIER=org.example.banana TARGET_NAME=BananaBeta \
  tools/local-feature-resources.sh > "$scratch/whatsapp-testflight.log" 2>&1; then echo 'Incomplete TestFlight feature flags accepted'; exit 1; fi
BANANA_MODULES="BANANA_FEATURE_WHATSAPP BANANA_FEATURE_VOICE" BANANA_RELEASE_CHANNEL=beta PRODUCT_BUNDLE_IDENTIFIER=org.example.banana.beta TARGET_NAME=BananaMacBetaDirect \
  tools/local-feature-resources.sh
export BANANA_LOCAL_EMAIL=YES BANANA_LOCAL_AI=YES
if BANANA_RELEASE_CHANNEL=testflight PRODUCT_BUNDLE_IDENTIFIER=org.example.banana TARGET_NAME=Banana \
  tools/local-feature-resources.sh > "$scratch/testflight.log" 2>&1; then echo 'TestFlight Email archive accepted'; exit 1; fi
BANANA_MODULES=BANANA_FEATURE_WHATSAPP BANANA_RELEASE_CHANNEL=beta PRODUCT_BUNDLE_IDENTIFIER=org.example.banana.beta TARGET_NAME=BananaMacBetaDirect \
  tools/local-feature-resources.sh
if BANANA_RELEASE_CHANNEL=beta PRODUCT_BUNDLE_IDENTIFIER=org.example.banana TARGET_NAME=BananaMacBetaDirect \
  tools/local-feature-resources.sh > "$scratch/wrong-identity.log" 2>&1; then echo 'AI archive accepted for primary identity'; exit 1; fi
export BANANA_LOCAL_AI=NO
unset BANANA_BUNDLE_ID
export BANANA_LOCAL_EMAIL=NO
tools/local-feature-resources.sh
[ ! -e "$scratch/Public.app/Contents/Resources/banana-local-features.txt" ]
printf 'int main(void) { return 0; }\n' > "$scratch/probe.c"
xcrun clang "$scratch/probe.c" -o "$scratch/Public.app/Contents/MacOS/probe"
tools/check-release.sh "$scratch" > "$scratch/check.log"
mkdir -p "$scratch/Model.mlmodelc"
echo '[{"userDefinedMetadata": {"source": "torch"}}]' > "$scratch/Model.mlmodelc/metadata.json"
tools/check-release.sh "$scratch" > "$scratch/check.log"
echo '[{"userDefinedMetadata": {"source": "torch", "date": "2026-09-11"}}]' > "$scratch/Model.mlmodelc/metadata.json"
if tools/check-release.sh "$scratch" > "$scratch/check.log" 2>&1; then echo 'Unordered model metadata accepted'; exit 1; fi
grep -q 'Not reproducible' "$scratch/check.log"
rm -rf "$scratch/Model.mlmodelc"
for marker in banana-local-ai-built-in banana-unreleased-modules-built-in; do
  printf '#include <stdio.h>\nint main(void) { puts("%s"); return 0; }\n' "$marker" > "$scratch/probe.c"
  xcrun clang "$scratch/probe.c" -o "$scratch/Public.app/Contents/MacOS/probe"
  if tools/check-release.sh "$scratch" > "$scratch/check.log" 2>&1; then echo "Binary marker accepted: $marker"; exit 1; fi
done
export TARGET_BUILD_DIR="$scratch" WRAPPER_NAME=Public.app
if tools/local-feature-resources.sh > "$scratch/archive-scan.log" 2>&1; then echo 'Archive binary scan bypassed'; exit 1; fi
printf '#include <stdio.h>\nint main(void) { puts("banana-local-ai-built-in banana-unreleased-modules-built-in MacWhatsAppAccount"); return 0; }\n' > "$scratch/probe.c"
xcrun clang "$scratch/probe.c" -o "$scratch/Public.app/Contents/MacOS/probe"
export SCRATCH="$scratch"
python3 - <<'PYTEST'
import os, pathlib, plistlib, shutil
app=pathlib.Path(os.environ['SCRATCH'])/'Integrated.app'
(app/'Contents/MacOS').mkdir(parents=True)
(app/'Contents/Helpers').mkdir(parents=True)
(app/'Contents/Resources/PiRuntime').mkdir(parents=True)
shutil.copy(pathlib.Path(os.environ['SCRATCH'])/'Public.app/Contents/MacOS/probe',app/'Contents/MacOS/probe')
(app/'Contents/Helpers/wacli').write_text('helper')
(app/'Contents/Resources/wacli-LICENSE').write_text('MIT')
(app/'Contents/Resources/import-desktop-text.py').write_text('print(1)')
(app/'Contents/Resources/dictation-model.json').write_text('{}')
(app/'Contents/Resources/banana-local-features.txt').write_text('AI\nEMAIL\nWHATSAPP\nVOICE\n')
(app/'Contents/Info.plist').write_bytes(plistlib.dumps(dict(CFBundleExecutable='probe',CFBundleIdentifier='org.example.banana.beta',BananaPrimaryBundleIdentifier='org.example.banana',BananaReleaseChannel='beta',BananaModules='BANANA_MODULE_EMAIL BANANA_FEATURE_WHATSAPP BANANA_FEATURE_VOICE',SUFeedURL='https://bananatheapp.com/updates/mac-beta/appcast.xml')))
PYTEST
tools/check-release.sh "$scratch/Integrated.app" > "$scratch/beta.log" 2>&1 || { cat "$scratch/beta.log"; exit 1; }
for pair in 'BananaReleaseChannel testflight' 'CFBundleIdentifier org.example.banana' 'SUFeedURL https://bananatheapp.com/updates/mac/appcast.xml'; do
  read -r key value <<< "$pair"
  /usr/libexec/PlistBuddy -c "Set :$key $value" "$scratch/Integrated.app/Contents/Info.plist"
  if tools/check-release.sh "$scratch/Integrated.app" > "$scratch/not-beta.log" 2>&1; then echo "AI bundle accepted with invalid $key"; exit 1; fi
  case "$key" in
    BananaReleaseChannel) original=beta;;
    CFBundleIdentifier) original=org.example.banana.beta;;
    SUFeedURL) original=https://bananatheapp.com/updates/mac-beta/appcast.xml;;
  esac
  /usr/libexec/PlistBuddy -c "Set :$key $original" "$scratch/Integrated.app/Contents/Info.plist"
done
python3 - "$scratch/Integrated.app/Contents/Info.plist" <<'PYTEST'
import pathlib, plistlib, sys
path = pathlib.Path(sys.argv[1])
info = plistlib.loads(path.read_bytes())
del info["SUFeedURL"]
info.update(BananaReleaseChannel="testflight", CFBundleIdentifier="org.example.banana", BananaServiceHost="beta-api.bananatheapp.com",
            BananaCloudContainer="iCloud.org.example.banana.beta",
            BananaModules="BANANA_MODULE_WORKOUTS BANANA_MODULE_FOOD BANANA_MODULE_NOTES BANANA_MODULE_PODCASTS BANANA_FEATURE_TRIP_LEARNING BANANA_MODULE_EMAIL BANANA_FEATURE_WHATSAPP BANANA_FEATURE_VOICE")
path.write_bytes(plistlib.dumps(info))
PYTEST
if tools/check-release.sh "$scratch/Integrated.app" > "$scratch/testflight-mac.log" 2>&1; then echo 'Mac TestFlight archive accepted'; exit 1; fi
ios="$scratch/TestFlight.app"
mkdir -p "$ios"
cp "$scratch/Integrated.app/Contents/Info.plist" "$scratch/Integrated.app/Contents/MacOS/probe" "$ios/"
cp -R "$scratch/Integrated.app/Contents/Resources/." "$ios/"
tools/check-release.sh "$ios" > "$scratch/testflight-beta.log" 2>&1 || { cat "$scratch/testflight-beta.log"; exit 1; }
/usr/libexec/PlistBuddy -c 'Set :BananaServiceHost api.bananatheapp.com' "$ios/Info.plist"
if tools/check-release.sh "$ios" > "$scratch/testflight-prod.log" 2>&1; then echo 'Production service accepted on TestFlight'; exit 1; fi
prod="$scratch/Production.app"
mkdir -p "$prod/Contents/MacOS" "$prod/Contents/Resources/PiRuntime"
printf '#include <stdio.h>\nint main(void) { puts("banana-local-ai-built-in"); return 0; }\n' > "$scratch/probe.c"
xcrun clang "$scratch/probe.c" -o "$prod/Contents/MacOS/probe"
python3 - "$prod/Contents/Info.plist" <<'PYTEST'
import plistlib, sys
with open(sys.argv[1], 'wb') as file:
    plistlib.dump(dict(CFBundleExecutable='probe', CFBundleIdentifier='org.example.banana',
                        BananaPrimaryBundleIdentifier='org.example.banana',
                        BananaReleaseChannel='stable', BananaModules=''), file)
PYTEST
marker="$prod/Contents/Resources/banana-local-features.txt"
printf 'AI\n' > "$marker"
/usr/libexec/PlistBuddy -c "Set :BananaReleaseChannel testflight" "$prod/Contents/Info.plist"
if tools/check-release.sh "$prod" > "$scratch/production-testflight.log" 2>&1; then echo 'TestFlight accepted without Beta features'; exit 1; fi
for channel in stable appstore; do
  /usr/libexec/PlistBuddy -c "Set :BananaReleaseChannel $channel" "$prod/Contents/Info.plist"
  tools/check-release.sh "$prod" > "$scratch/production-ai.log" 2>&1 || { cat "$scratch/production-ai.log"; exit 1; }
  printf 'EMAIL\n' >> "$marker"
  if tools/check-release.sh "$prod" > "$scratch/production-email.log" 2>&1; then echo "Email marker accepted for $channel"; exit 1; fi
  printf 'AI\nWHATSAPP\n' > "$marker"
  if tools/check-release.sh "$prod" > "$scratch/production-whatsapp.log" 2>&1; then echo "WhatsApp marker accepted for $channel"; exit 1; fi
  printf 'AI\nVOICE\n' > "$marker"
  if tools/check-release.sh "$prod" > "$scratch/production-voice.log" 2>&1; then echo "Voice marker accepted for $channel"; exit 1; fi
  printf 'AI\n' > "$marker"
  echo '{}' > "$prod/Contents/Resources/dictation-model.json"
  if tools/check-release.sh "$prod" > "$scratch/production-voice-res.log" 2>&1; then echo "Voice resource accepted for $channel"; exit 1; fi
  rm -f "$prod/Contents/Resources/dictation-model.json"
done
printf '#include <stdio.h>\nint main(void) { puts("banana-unreleased-modules-built-in"); return 0; }\n' > "$scratch/probe.c"
xcrun clang "$scratch/probe.c" -o "$prod/Contents/MacOS/probe"
if tools/check-release.sh "$prod" > "$scratch/production-email.log" 2>&1; then echo 'Production Email binary accepted'; exit 1; fi
printf '#include <stdio.h>\nint main(void) { puts("MacWhatsAppAccount"); return 0; }\n' > "$scratch/probe.c"
xcrun clang "$scratch/probe.c" -o "$prod/Contents/MacOS/probe"
if tools/check-release.sh "$prod" > "$scratch/production-whatsapp.log" 2>&1; then echo 'Production WhatsApp binary accepted'; exit 1; fi
printf '#include <stdio.h>\nint main(void) { puts("SystemDictationController"); return 0; }\n' > "$scratch/probe.c"
xcrun clang "$scratch/probe.c" -o "$prod/Contents/MacOS/probe"
if tools/check-release.sh "$prod" > "$scratch/production-voice.log" 2>&1; then echo 'Production Voice binary accepted'; exit 1; fi
echo 'Local feature resource and release guard checks passed.'
