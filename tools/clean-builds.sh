#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

case "${1:-}" in
    --nightly)
        shift
        exec tools/agents/xcode-lock.sh -l build python3 tools/agents/storage.py "$@"
        ;;
esac

KEEP="ios-prod ios-prod-watch dsyms ios-testflight mac-testflight ios-appstore mac-appstore ios-appstore-check mac-appstore-check site-fonts test-scratch"
free() { df -k . | awk 'NR==2 { print $4 }'; }
before=$(free)

dry=0 worktrees=0
while [ $# -gt 0 ]; do
    case "$1" in
        -n) dry=1; shift ;;
        --worktrees) worktrees=1; shift ;;
        *) break ;;
    esac
done
verb=deleted; [ "$dry" = 1 ] && verb="would delete"
left=$(mktemp "${TMPDIR:-/tmp}/clean-builds.XXXXXX")
trap 'rm -f "$left"' EXIT
remove() {
    rm -rf "$1" 2>/dev/null || { echo "could not delete $1"; echo "$1" >> "$left"; }
}

executables=$(ps -axww -o comm=) || { echo "Cannot check running programs" >&2; exit 1; }

clean() {
    [ -d "$1" ] || return 0
    if [ -e "$1/.keep-build" ]; then echo "kept    $1 (.keep-build)"; return 0; fi
    full=$(cd "$1" && pwd -P)
    if printf '%s\n' "$executables" | grep -Fq -- "$full/"; then echo "in use  $1 (running program)"; return 0; fi
    if pgrep -f "xcodebuild.*($1|$full)" >/dev/null 2>&1; then echo "in use  $1"; return 0; fi
    echo "$verb $1 ($(du -sh "$1" 2>/dev/null | cut -f1))"
    [ "$dry" = 1 ] || remove "$1"
}

sweep() {  # sweep BUILD_DIR: everything in a .build but the symbols and marked folders
    for dir in "$1"/*; do
        [ -d "$dir" ] || continue
        case " $KEEP " in *" $(basename "$dir") "*) echo "kept    $dir"; continue ;; esac
        clean "$dir"
    done
}

sweep .build
for dir in .claude/worktrees/*/.build; do sweep "$dir"; done
for dir in "$@"; do clean "$dir"; done

if [ "$worktrees" = 1 ]; then
    here=$(pwd -P)
    busy=$(lsof -a -d cwd -Fcn 2>/dev/null | awk '/^c/ { c = substr($0, 2) } /^n/ { if (c !~ /^-?(zsh|bash|sh|login|tmux|screen|Orca.*|orca-terminal-host)$/) print substr($0, 2) }')
    git worktree list --porcelain | sed -n 's/^worktree //p' | while read -r tree; do
        [ "$tree" = "$here" ] && continue
        [ -d "$tree/.build" ] || continue
        if [ -e "$tree/.agent-owner" ]; then echo "busy    $tree (.agent-owner)"; continue; fi
        if printf '%s\n' "$busy" | grep -q "^$tree\(/\|$\)"; then echo "busy    $tree (a program is working in it)"; continue; fi
        if [ -n "$(find "$tree/.build" -maxdepth 2 -newermt "-${BANANA_IDLE_HOURS:-6} hours" 2>/dev/null | head -1)" ]; then
            echo "busy    $tree (built in the last ${BANANA_IDLE_HOURS:-6} hours)"; continue
        fi
        sweep "$tree/.build"
    done
    for dir in "$HOME"/Library/Developer/Xcode/DerivedData/*-*; do
        [ -d "$dir" ] || continue
        [ -n "$(find "$dir" -maxdepth 1 -mtime -3 2>/dev/null | head -1)" ] && continue
        if [ "$(du -sk "$dir" | cut -f1)" -lt 1024 ]; then [ "$dry" = 1 ] || remove "$dir"; continue; fi
        clean "$dir"
    done
fi

cas="${BANANA_XCODE_CAS:-$HOME/Library/Caches/banana-xcode-cas}"
if [ -d "$cas" ]; then
    cas_gb=$(( $(du -sk "$cas" | cut -f1) / 1048576 ))
    if [ "$cas_gb" -lt "${BANANA_CACHE_LIMIT_GB:-15}" ]; then
        echo "kept    $cas (${cas_gb} GB, cap ${BANANA_CACHE_LIMIT_GB:-15} GB)"
    elif pgrep -x xcodebuild >/dev/null 2>&1; then
        echo "in use  $cas (${cas_gb} GB, over its cap; a build is running)"
    else
        echo "$verb $cas (${cas_gb} GB, over its ${BANANA_CACHE_LIMIT_GB:-15} GB cap)"
        [ "$dry" = 1 ] || remove "$cas"
    fi
fi

if pgrep -x xctrace >/dev/null 2>&1; then
    echo "in use  \$TMPDIR/instruments*.ktrace (xctrace running)"
else
    for f in "${TMPDIR:-/tmp}"/instruments*.ktrace; do
        [ -e "$f" ] || continue
        echo "$verb $f ($(du -sh "$f" | cut -f1))"
        [ "$dry" = 1 ] || rm -f "$f"
    done
fi

echo "freed $(( ($(free) - before) / 1048576 )) GB; $(( $(free) / 1048576 )) GB free"
[ ! -s "$left" ] || { echo "$(wc -l < "$left" | tr -d ' ') could not be deleted (above)"; exit 1; }
