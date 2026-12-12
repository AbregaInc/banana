#!/bin/sh
set -eu
case " ${BANANA_MODULES:-} " in
    *" BANANA_FEATURE_WHATSAPP "*) ;;
    *)
        rm -f "${BUILT_PRODUCTS_DIR:-}/libBananaWhatsApp.a" "${TARGET_BUILD_DIR:-}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:-}/wacli-LICENSE"
        exit 0
        ;;
esac
case "${TARGET_NAME:-}:${CONFIGURATION:-}:${ACTION:-build}" in
    BananaLocalBeta:Debug:build) ;;
    BananaBeta:TestFlight:build|BananaBeta:TestFlight:install)
        python3 "$SRCROOT/tools/modules/modules.py" testflight-target BananaBeta
        ;;
    BananaBeta:Release:build)
        [ "${BANANA_RELEASE_CHANNEL:-}" = beta ] || { echo "Mobile WhatsApp Release requires Beta channel." >&2; exit 1; }
        ;;
    *) echo "Mobile WhatsApp requires local Debug or a dedicated Beta build." >&2; exit 1 ;;
esac
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/local/go/bin"
base="$SRCROOT/tools/whatsapp"
digest=ca8ba520250af5f81c00a62f0ba6ee2eae5f721d28ed6b383f21d2ec4d489e40
archive="$DERIVED_FILE_DIR/wacli-mobile-source.tgz"
out="$BUILT_PRODUCTS_DIR/libBananaWhatsApp.a"
resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
mkdir -p "$DERIVED_FILE_DIR" "$BUILT_PRODUCTS_DIR" "$resources"
key=$(cat "$base/mobile/build.sh" "$base"/mobile/*.go "$base"/connector/*.go "$base"/connector/store/*.go \
  "$base/history-classification.patch" "$base/profile-preview.patch" "$base/polls.patch" \
  "$base/message-actions.patch" "$base/automatic-history.patch" | shasum -a 256 | cut -d' ' -f1)
platform_tag="${PLATFORM_NAME:-iphoneos}-$(printf '%s' "${ARCHS:-arm64}" | tr ' ' '_')-${IPHONEOS_DEPLOYMENT_TARGET:-18.0}"
cached_lib="$DERIVED_FILE_DIR/libBananaWhatsApp-$platform_tag-$key.a"
cached_license="$DERIVED_FILE_DIR/wacli-LICENSE-$key"
if [ ! -f "$cached_lib" ] || [ ! -f "$cached_license" ]; then
    if [ ! -f "$archive" ] || [ "$(shasum -a 256 "$archive" | cut -d' ' -f1)" != "$digest" ]; then
        curl -fLsS --retry 2 https://codeload.github.com/openclaw/wacli/tar.gz/refs/tags/v0.27.0 -o "$archive.part"
        test "$(shasum -a 256 "$archive.part" | cut -d' ' -f1)" = "$digest"
        mv "$archive.part" "$archive"
    fi
    work=$(mktemp -d "$DERIVED_FILE_DIR/mobile.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    tar -xzf "$archive" --strip-components=1 -C "$work"
    cd "$work"
    for name in history-classification profile-preview polls message-actions automatic-history; do patch -s -p1 < "$base/$name.patch"; done
    cp "$base"/connector/*.go internal/app/
    cp "$base"/connector/store/*.go internal/store/
    mkdir cmd/banana-mobile
    cp "$base"/mobile/*.go cmd/banana-mobile/
    env -u IPHONEOS_DEPLOYMENT_TARGET -u TVOS_DEPLOYMENT_TARGET -u WATCHOS_DEPLOYMENT_TARGET SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" MACOSX_DEPLOYMENT_TARGET=14.0 go test -mod=readonly -tags sqlite_fts5 ./cmd/banana-mobile
    for arch in $ARCHS; do
        case "$arch" in arm64) goarch=arm64;; x86_64) goarch=amd64;; *) exit 1;; esac
        triple="$arch-apple-ios${IPHONEOS_DEPLOYMENT_TARGET}"
        if [ "$PLATFORM_NAME" = iphonesimulator ]; then triple="$triple-simulator"; fi
        flags="-target $triple -isysroot $(xcrun --sdk "$PLATFORM_NAME" --show-sdk-path)"
        GOOS=ios GOARCH="$goarch" CGO_ENABLED=1 CC="$(xcrun -f clang)" CGO_CFLAGS="$flags" CGO_LDFLAGS="$flags" go build -mod=readonly -tags libsqlite3,sqlite_omit_load_extension -buildmode=c-archive -o "$work/$arch.a" ./cmd/banana-mobile
    done
    xcrun lipo -create "$work"/*.a -output "$cached_lib.part"
    mv "$cached_lib.part" "$cached_lib"
    cp LICENSE "$cached_license.part"
    mv "$cached_license.part" "$cached_license"
fi
cp "$cached_lib" "$out"
cp "$cached_license" "$resources/wacli-LICENSE"
