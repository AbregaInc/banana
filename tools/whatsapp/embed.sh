#!/bin/sh
set -eu
dest="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH"
helper="$dest/Helpers/wacli"
license="$dest/Resources/wacli-LICENSE"
case " ${BANANA_MODULES:-} " in
    *" BANANA_FEATURE_WHATSAPP "*) enabled=YES ;;
    *) enabled=NO ;;
esac
if [ "$enabled" != YES ]; then
    rm -f "$helper" "$license" "$dest/Resources/import-desktop-text.py"
    exit 0
fi
case "${TARGET_NAME:-}:${CONFIGURATION:-}:${ACTION:-build}" in
    BananaMacDirect:Debug:build|BananaMacLocalBeta:Debug:build|BananaMacBeta:Debug:build|BananaMacBeta:Release:build) ;;
    BananaMacBeta:TestFlight:build|BananaMacBeta:TestFlight:install)
        python3 "$SRCROOT/tools/modules/modules.py" testflight-target BananaMacBeta ;;
    BananaMacBetaDirect:Release:build|BananaMacBetaDirect:Release:install)
        [ "${BANANA_RELEASE_CHANNEL:-}" = beta ] || { echo "WhatsApp requires Beta release channel." >&2; exit 1; } ;;
    *) echo "WhatsApp requires local Mac Debug or a dedicated Beta build." >&2; exit 1 ;;
esac
mkdir -p "$dest/Helpers" "$dest/Resources"
sh "$SRCROOT/tools/whatsapp/build-local-helper.sh" "$helper" "$license"
cp "$SRCROOT/tools/whatsapp/import-desktop-text.py" "$dest/Resources/import-desktop-text.py"
chmod 755 "$helper"
/bin/sh "$SRCROOT/tools/whatsapp/sign-helper.sh" "$helper"
