#!/bin/sh
set -eu
cd "$(dirname "$0")"
dest="${BANANA_LOCK_DIR:-$HOME/.config/banana-agents}"
if [ "${1:-}" = --check ]; then
  cmp -s storage.py "$dest/storage.py" && cmp -s xcode-lock.sh "$dest/xcode-lock.sh" && { echo "xcode-lock.sh is current"; exit 0; }
  echo "xcode-lock.sh in $dest differs from this checkout's; run tools/agents/install.sh"
  exit 1
fi
mkdir -p "$dest"
cp storage.py "$dest/.storage.py.new"
mv -f "$dest/.storage.py.new" "$dest/storage.py"
cp xcode-lock.sh "$dest/.xcode-lock.sh.new"
chmod 755 "$dest/.xcode-lock.sh.new"
mv -f "$dest/.xcode-lock.sh.new" "$dest/xcode-lock.sh"
echo "installed $dest/xcode-lock.sh"
