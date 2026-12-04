#!/bin/zsh
set -uo pipefail
DENY="${BANANA_EXPORT_DENY:-$HOME/.config/banana/public-export.deny}"
ALLOW="${BANANA_EXPORT_ALLOW:-$HOME/.config/banana/public-export.allow}"
[[ -f "$DENY" ]] || { echo "No $DENY: nothing was checked for private text." >&2; exit 2; }
PATTERNS="$(grep -v '^#' "$DENY" | grep . || true)"
[[ -n "$PATTERNS" ]] || { echo "$DENY holds no patterns: nothing was checked for private text." >&2; exit 2; }
ALLOW_SED=""
[[ -f "$ALLOW" ]] && ALLOW_SED="$(grep -v '^#' "$ALLOW" | grep . | sed -e 's/[][\.*^$/]/\\&/g' -e 's#.*#s/&//g#' || true)"

SCRATCH=""
cleanup() { [[ -n "$SCRATCH" ]] && rm -rf "$SCRATCH"; }
trap cleanup EXIT
if [[ "${1:-}" == --commit || "${1:-}" == --changes ]]; then
    REV="${2:?usage: tools/private-text-check.sh --commit|--changes <rev>}"
    SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/private-text-check.XXXXXX")"
    PATHS=()
    if [[ "$1" == --changes ]] && git rev-parse -q --verify "$REV^" >/dev/null 2>&1; then
        PATHS=("${(@0)$(git diff-tree -z -r --no-commit-id --diff-filter=AMRC --name-only "$REV^" "$REV")}")
        PATHS=("${(@)PATHS:#}")
        [[ ${#PATHS} -gt 0 ]] || exit 0
    fi
    git archive "$REV" -- "${PATHS[@]}" | tar -x -C "$SCRATCH" || { echo "Could not read the files of $REV." >&2; exit 2; }
    DIR="$SCRATCH"
else
    DIR="${1:?usage: tools/private-text-check.sh <folder> | --commit <rev>}"
    [[ -d "$DIR" ]] || { echo "$DIR is not a folder." >&2; exit 2; }
fi

PATTERN_FILE="$(mktemp "${TMPDIR:-/tmp}/private-text-patterns.XXXXXX")"
print -r -- "$PATTERNS" > "$PATTERN_FILE"
if [[ "${BANANA_CHECK_ENGINE:-}" != grep ]] && command -v rg >/dev/null 2>&1; then
    search() { rg -n --no-ignore --hidden --no-messages -g '!.git' -f "$PATTERN_FILE" .; }
    rematch() { rg -f "$PATTERN_FILE"; }
else
    search() { LC_ALL=C grep -rIEn --exclude-dir=.git -f "$PATTERN_FILE" .; }
    rematch() { LC_ALL=C grep -E -f "$PATTERN_FILE"; }
fi
CANDIDATES="$(cd "$DIR" && search | sed 's#^\./##' || true)"
HITS=""
if [[ -n "$CANDIDATES" ]]; then
    HITS="$(print -r -- "$CANDIDATES" | sed -f <(print -r -- "$ALLOW_SED") | rematch | cut -c1-200 || true)"
fi
rm -f "$PATTERN_FILE"
if [[ -n "$HITS" ]]; then
    print -r -- "$HITS" | head -200
    echo "$(print -r -- "$HITS" | wc -l | tr -d ' ') lines in $(print -r -- "$HITS" | cut -d: -f1 | sort -u | wc -l | tr -d ' ') files hold private text (first 200 shown)." >&2
    exit 1
fi
exit 0
