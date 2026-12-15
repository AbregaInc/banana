#!/bin/sh
set -eu
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/local/go/bin"
version=0.27.0
digest=ca8ba520250af5f81c00a62f0ba6ee2eae5f721d28ed6b383f21d2ec4d489e40
patchfile="$SRCROOT/tools/whatsapp/history-classification.patch"
archive="$DERIVED_FILE_DIR/wacli-$version-source.tar.gz"
platform=$(uname -m)
case "$platform" in
    arm64) arch=arm64 ;;
    x86_64) arch=amd64 ;;
    *) exit 1 ;;
esac
profilepatch="$SRCROOT/tools/whatsapp/profile-preview.patch"
pollpatch="$SRCROOT/tools/whatsapp/polls.patch"
actionpatch="$SRCROOT/tools/whatsapp/message-actions.patch"
auto="$SRCROOT/tools/whatsapp"
key=$(cat "$auto/automatic-history.patch" "$auto"/connector/*.go "$auto"/connector/store/*.go "$patchfile" "$profilepatch" "$pollpatch" "$actionpatch" | shasum -a 256 | cut -d' ' -f1)
binary="$DERIVED_FILE_DIR/wacli-$version-$arch-$key"
if [ ! -x "$binary" ]; then
    if [ ! -f "$archive" ] || [ "$(shasum -a 256 "$archive" | cut -d' ' -f1)" != "$digest" ]; then
        curl -fLsS --retry 2 "https://codeload.github.com/openclaw/wacli/tar.gz/refs/tags/v$version" -o "$archive.part"
        [ "$(shasum -a 256 "$archive.part" | cut -d' ' -f1)" = "$digest" ]
        mv "$archive.part" "$archive"
    fi
    work=$(mktemp -d "$DERIVED_FILE_DIR/wacli-source.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    tar -xzf "$archive" --strip-components=1 -C "$work"
    cd "$work"
    patch -s -p1 < "$patchfile"
    patch -s -p1 < "$profilepatch"
    patch -s -p1 < "$pollpatch"
    patch -s -p1 < "$actionpatch"
    patch -s -p1 < "$auto/automatic-history.patch"
    cp "$auto"/connector/*.go internal/app/
    cp "$auto"/connector/store/*.go internal/store/
    go test -mod=readonly -tags sqlite_fts5 ./internal/app ./internal/store -run "^TestBananaHistory"
    GOOS=darwin GOARCH="$arch" CGO_ENABLED=1 go build -mod=readonly -trimpath -tags sqlite_fts5 -ldflags "-s -w -X main.version=$version-banana" -o "$binary.part" ./cmd/wacli
    mv "$binary.part" "$binary"
fi
cp "$binary" "$1"
tar -xOzf "$archive" "wacli-$version/LICENSE" > "$2"
