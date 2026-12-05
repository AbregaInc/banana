#!/bin/zsh
# Text that must not go public. Every line of ~/.config/banana/public-export.deny (one extended
# regex per line: the team id, device ids, private addresses and names) is searched for in text
# files, after the public literals of ~/.config/banana/public-export.allow (one per line, such as
# the support address) are taken out of each line.
#
#   tools/private-text-check.sh <folder>          the text files under a folder (an export)
#   tools/private-text-check.sh --commit <rev>    the files of a commit, as git holds them
#   tools/private-text-check.sh --changes <rev>   only the files that commit adds, changes or renames
#                                                 against its first parent (all of them for a root)
#
# Prints path:line:text for each hit (the first 200) and exits 1; exits 0 when nothing was found;
# exits 2 when the deny list is missing, so that a caller never takes "unchecked" for "clean".
#
# The hits are collected whole, then shown: a `head` inside a condition made grep die of SIGPIPE
# past 200 hits, pipefail turned that into "no hits", and 262 files of private text went into an
# export (30 Oct 2026).
set -uo pipefail
fail() { echo "Private-text check could not complete: $1" >&2; exit 2; }
DENY="${BANANA_EXPORT_DENY:-$HOME/.config/banana/public-export.deny}"
ALLOW="${BANANA_EXPORT_ALLOW:-$HOME/.config/banana/public-export.allow}"
[[ -f "$DENY" && -r "$DENY" ]] || fail "missing or unreadable deny list; nothing was checked for private text"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/private-text-check.XXXXXX") || fail "temporary directory"
trap 'rm -rf -- "$scratch"' EXIT
awk 'NF && !/^#/' "$DENY" > "$scratch/patterns" || fail "deny list"
[[ -s "$scratch/patterns" ]] || fail "empty deny list"
if [[ -e "$ALLOW" ]]; then
    awk 'NF && !/^#/' "$ALLOW" > "$scratch/allowed" || fail "allow list"
else
    : > "$scratch/allowed" || fail "temporary allow list"
fi

if [[ "${1:-}" == --commit || "${1:-}" == --changes ]]; then
    REV="${2:?usage: tools/private-text-check.sh --commit|--changes <rev>}"
    git rev-parse -q --verify "$REV^{commit}" >/dev/null || fail "revision"
    PATHS=()
    if [[ "$1" == --changes ]] && git rev-parse -q --verify "$REV^" >/dev/null; then
        git diff-tree -z -r --no-commit-id --diff-filter=AMRC --name-only "$REV^" "$REV" > "$scratch/paths" || fail "changed files"
        while IFS= read -r -d "" item; do PATHS+=("$item"); done < "$scratch/paths"
        (( ${#PATHS} )) || exit 0
    fi
    DIR="$scratch/tree"
    mkdir "$DIR" || fail "export directory"
    git archive "$REV" -- "${PATHS[@]}" | tar -x -C "$DIR" || fail "commit archive"
else
    DIR="${1:?usage: tools/private-text-check.sh <folder> | --commit <rev>}"
    [[ -d "$DIR" ]] || fail "source folder"
fi

if [[ "${BANANA_CHECK_ENGINE:-}" != grep ]] && command -v rg >/dev/null 2>&1; then
    search() { rg -n --no-ignore --hidden -g '!.git' -f "$scratch/patterns" .; }
    rematch() { rg -f "$scratch/patterns"; }
else
    search() { LC_ALL=C grep -rIEn --exclude-dir=.git -f "$scratch/patterns" .; }
    rematch() { LC_ALL=C grep -E -f "$scratch/patterns"; }
fi
# Search backends use 1 for zero matches. No other failure can authorize publication.
(cd "$DIR" || exit 2; search) > "$scratch/candidates" 2>/dev/null
rc=$?
(( rc == 1 )) && exit 0
(( rc == 0 )) || fail "source scan"
awk 'FILENAME == ARGV[1] { allowed[++n]=$0; next }
    { sub(/^\.\//, ""); for (i=1; i<=n; i++) while (pos=index($0,allowed[i])) $0=substr($0,1,pos-1) substr($0,pos+length(allowed[i])); print }'     "$scratch/allowed" "$scratch/candidates" > "$scratch/filtered" || fail "allow-list filtering"
rematch < "$scratch/filtered" > "$scratch/matches" 2>/dev/null
rc=$?
(( rc == 1 )) && exit 0
(( rc == 0 )) || fail "filtered scan"
cut -c1-200 "$scratch/matches" > "$scratch/display" || fail "output"
head -200 "$scratch/display"
counts=$(awk '{ line=$0; sub(/:[0-9]+:.*/, "", line); files[line]=1 } END { print NR " lines in " length(files) " files" }' "$scratch/matches") || fail "output counts"
echo "$counts hold private text (first 200 shown)." >&2
exit 1
