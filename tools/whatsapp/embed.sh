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
    rm -f "$helper" "$license"
    exit 0
fi
case "${TARGET_NAME:-}:${CONFIGURATION:-}:${ACTION:-build}" in
    BananaMacDirect:Debug:build|BananaMacLocalBeta:Debug:build) ;;
    *) echo "WhatsApp is limited to local Mac Debug builds." >&2; exit 1 ;;
esac
archive="$DERIVED_FILE_DIR/wacli-0.27.0-universal.tar.gz"
digest=e49465ae2e50ae7a06974a5a09adb4430451ad185dcf374bdbf8b743b423d04a
verify() { [ -f "$1" ] && [ "$(shasum -a 256 "$1" | cut -d' ' -f1)" = "$digest" ]; }
if ! verify "$archive"; then
    curl --fail --silent --show-error --location --retry 2 https://github.com/openclaw/wacli/releases/download/v0.27.0/wacli_0.27.0_universal_darwin_all.tar.gz -o "$archive.part"
    verify "$archive.part"
    mv "$archive.part" "$archive"
fi
mkdir -p "$dest/Helpers" "$dest/Resources"
tar -xOf "$archive" ./wacli > "$helper"
chmod 755 "$helper"
tar -xOf "$archive" ./LICENSE > "$license"
codesign --force --timestamp=none --options runtime --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --entitlements "$SRCROOT/tools/whatsapp/helper.entitlements" "$helper"
