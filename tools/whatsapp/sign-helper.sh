#!/bin/sh
set -eu
helper=$1
entitlements="$SRCROOT/$CODE_SIGN_ENTITLEMENTS"
plutil -lint -- "$entitlements" >/dev/null
sandbox=$(plutil -extract 'com\.apple\.security\.app-sandbox' raw -o - -- "$entitlements" 2>/dev/null || true)
set --
if [ "$sandbox" = true ] || [ "${ENABLE_APP_SANDBOX:-NO}" = YES ]; then
    set -- --entitlements "$SRCROOT/tools/whatsapp/helper.entitlements"
fi
codesign --force --timestamp=none --options runtime --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$@" "$helper"
