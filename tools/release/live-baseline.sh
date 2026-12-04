live_revision() {
  curl -fsS "$1/v1/source" 2>/dev/null |
    python3 -c 'import json,sys; print(json.load(sys.stdin).get("revision",""))' 2>/dev/null
}

contains_live_revision() {
  local live=$1 rev=${2:-HEAD}
  if [ -z "$live" ]; then echo "the live revision is unknown"; return 1; fi
  if ! git cat-file -e "$live^{commit}" 2>/dev/null; then
    echo "the live revision ${live:0:12} is not in this clone (git fetch origin)"; return 1
  fi
  if ! git merge-base --is-ancestor "$live" "$rev"; then
    echo "${rev} does not contain the live revision ${live:0:12}: branch from it and cherry-pick the change"
    return 1
  fi
}
