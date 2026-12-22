#!/bin/bash
set -euo pipefail
for setting in BANANA_LOCAL_AI BANANA_LOCAL_EMAIL; do
  case "${!setting:-NO}" in
    YES|NO) ;;
    *) echo "error: $setting must be YES or NO"; exit 1 ;;
  esac
done
whatsapp_enabled=NO
voice_enabled=NO
case " ${BANANA_MODULES:-} " in
  *" BANANA_FEATURE_WHATSAPP "*) whatsapp_enabled=YES ;;
esac
case " ${BANANA_MODULES:-} " in
  *" BANANA_FEATURE_VOICE "*) voice_enabled=YES ;;
esac
if [ "${ACTION:-}" = install ]; then
  if [ "${BANANA_RELEASE_CHANNEL:-}" = owner ]; then
    echo "error: The owner device build is never archived."; exit 1
  elif [ "${BANANA_RELEASE_CHANNEL:-}" = testflight ]; then
    python3 "$SRCROOT/tools/modules/modules.py" testflight-target "${TARGET_NAME:-}"
  elif [ "${BANANA_RELEASE_CHANNEL:-}" = appstore ] || [ "${BANANA_RELEASE_CHANNEL:-}" = stable ]; then
    case "${CONFIGURATION:-}:${TARGET_NAME:-}:${BANANA_RELEASE_CHANNEL:-}" in
      AppStore:Banana:appstore|AppStore:BananaMac:appstore|Release:Banana:stable|Release:BananaMac:stable|Release:BananaMacDirect:stable) ;;
      *) echo "error: Unexpected production target or configuration."; exit 1 ;;
    esac
    if [ -z "${BANANA_BUNDLE_ID:-}" ] || [ "${PRODUCT_BUNDLE_IDENTIFIER:-}" != "$BANANA_BUNDLE_ID" ] ||
       [ "${BANANA_LOCAL_EMAIL:-NO}" != YES ] || [ "${BANANA_MODULES:-}" != BANANA_MODULE_EMAIL ] ||
       [ "${BANANA_SERVICE_HOST:-}" != api.bananatheapp.com ]; then
      echo "error: Production requires the primary identity, production service and only the Email module."; exit 1
    fi
  elif [ "${BANANA_LOCAL_EMAIL:-NO}" = YES ] || [ "$whatsapp_enabled" = YES ] || [ "$voice_enabled" = YES ]; then
    if [ -z "${BANANA_BUNDLE_ID:-}" ] || [ "${PRODUCT_BUNDLE_IDENTIFIER:-}" != "$BANANA_BUNDLE_ID.beta" ] ||
       [ "${BANANA_RELEASE_CHANNEL:-}" != beta ] || [ "${TARGET_NAME:-}" != BananaMacBetaDirect ]; then
      echo "error: Unexpected distribution target for local features."; exit 1
    fi
  fi
fi
resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
mkdir -p "$resources"
for source in "$SRCROOT"/Banana/Pi/Resources/*; do
  destination="$resources/$(basename "$source")"
  if [ "${BANANA_LOCAL_AI:-NO}" = YES ]; then
    cp "$source" "$destination"
  else
    rm -f "$destination"
  fi
done
if [ "${BANANA_LOCAL_AI:-NO}" != YES ]; then
  rm -rf "$resources/PiRuntime" "$resources/MlxServe"
fi
if [ "$voice_enabled" != YES ]; then
  rm -f "$resources/dictation-model.json"
fi
if { [ "${CONFIGURATION:-}" = AppStore ] || [ "${CONFIGURATION:-}:${BANANA_RELEASE_CHANNEL:-}" = Release:stable ]; } &&
   [ -f "$resources/PrivacyInfo.xcprivacy" ]; then
  cp "$SRCROOT/Config/Generated/AppStore-PrivacyInfo.xcprivacy" "$resources/PrivacyInfo.xcprivacy"
fi
marker="$resources/banana-local-features.txt"
rm -f "$marker"
if [ "${BANANA_LOCAL_AI:-NO}" = YES ]; then echo AI >> "$marker"; fi
if [ "${BANANA_LOCAL_EMAIL:-NO}" = YES ]; then echo EMAIL >> "$marker"; fi
if [ "$whatsapp_enabled" = YES ]; then echo WHATSAPP >> "$marker"; fi
if [ "$voice_enabled" = YES ]; then echo VOICE >> "$marker"; fi

if [ "${ACTION:-}" = install ] && [ -n "${WRAPPER_NAME:-}" ]; then
  "$SRCROOT/tools/check-release.sh" "$TARGET_BUILD_DIR/$WRAPPER_NAME"
fi
