#!/bin/zsh
emulate -L zsh
root="${BANANA_LOCK_DIR:-$HOME/.config/banana-agents}"
here=${0:A:h}
mkdir -p "$root"

lock_dir() {  # name -> folder; "build" keeps the original path so old and new callers share it
  case "$1" in
    build) print -r -- "$root/xcode.lock" ;;
    *) print -r -- "$root/$1.lock" ;;
  esac
}

started() { ps -o lstart= -p "$1" 2>/dev/null | tr -s ' ' }

alive() {  # pid [recorded start]: running, and the same process that was recorded
  [ -n "$1" ] && kill -0 "$1" 2>/dev/null || return 1
  [ -z "${2:-}" ] || [ "$(started "$1")" = "$2" ]
}

ancestor() {  # is pid $1 this process or one of its parents?
  local p=$$
  while [ -n "$p" ] && [ "$p" -gt 1 ]; do
    [ "$p" = "$1" ] && return 0
    p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
  done
  return 1
}

stale() {  # lock folder whose owner and command have both gone
  local dir=$1 pid start child cstart
  pid=$(cut -d' ' -f1 "$dir/owner" 2>/dev/null)
  start=$(cat "$dir/start" 2>/dev/null)
  { read -r child cstart < "$dir/child"; } 2>/dev/null
  [ -n "$pid" ] || { [ -n "$(find "$dir" -maxdepth 0 -mmin +1 2>/dev/null)" ]; return; }
  alive "$pid" "$start" && return 1
  [ -n "$child" ] && alive "$child" "$cstart" && return 1
  return 0
}

storage_check() {
  local storage="$here/storage.py" available
  [[ -f "$storage" ]] || return 0
  available=$(df -k . | awk 'END {print $4}')
  [[ "$available" == <-> ]] && (( available < 50 * 1048576 )) || return 0
  python3 "$storage" --preflight --root "$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
}

if [ "${1:-}" = --take ]; then
  name=${2:?usage: --take NAME PID LABEL}; holder=${3:?usage: --take NAME PID LABEL}; label=${4:-$name}
  dir=$(lock_dir "$name"); said=""
  until mkdir "$dir" 2>/dev/null; do
    if stale "$dir"; then rm -rf "$dir"; continue; fi
    owner=$(cat "$dir/owner" 2>/dev/null)
    if [ "$owner" != "$said" ]; then print -u2 "xcode-lock: waiting for $name ($owner)"; said=$owner; fi
    sleep "${BANANA_LOCK_POLL:-5}"
  done
  print -r -- "$holder $(date '+%H:%M') $label" > "$dir/owner"
  started "$holder" > "$dir/start"
  storage_check || { rm -rf "$dir"; exit 1; }
  exit 0
fi

if [ "${1:-}" = --drop ]; then
  name=${2:?usage: --drop NAME PID}; holder=${3:?usage: --drop NAME PID}
  dir=$(lock_dir "$name")
  [ "$(cut -d' ' -f1 "$dir/owner" 2>/dev/null)" = "$holder" ] && rm -rf "$dir"
  exit 0
fi

if [ "${1:-}" = --status ]; then
  for dir in "$root"/*.lock(N); do
    n=${dir:t:r}; [ "$n" = xcode ] && n=build
    printf '%-28s %s\n' "$n" "$(cat "$dir/owner" 2>/dev/null)"
    [ -f "$dir/path" ] && printf '%-28s   %s\n' '' "$(cat "$dir/path")"
  done
  exit 0
fi

names=(); dirs=()
while [ $# -gt 0 ]; do
  case "$1" in
    -l) names+=("$2"); shift 2 ;;
    -d) dirs+=("$2"); shift 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] || { print -u2 "usage: ${0:t} [-l NAME]... [-d DERIVED_DATA]... command [args...]"; exit 2; }
[ ${#names} -gt 0 ] || [ ${#dirs} -gt 0 ] || names=(build)

wanted=(); paths=()
for d in "${dirs[@]}"; do
  mkdir -p "$d" 2>/dev/null
  real=$(cd "$d" 2>/dev/null && pwd -P) || real="${d:A}"
  wanted+=("dd-$(print -rn -- "$real" | md5 -q | cut -c1-12)"); paths+=("$real")
done
for n in "${names[@]}"; do wanted+=("$n"); paths+=(""); done

held=":${BANANA_LOCKS_HELD:-}:"
mine=()
release() { for n in "${mine[@]}"; do rm -rf "$(lock_dir "$n")"; done; mine=() }

said=""
while :; do
  blocked=""
  for i in {1..${#wanted}}; do
    n=${wanted[$i]}; dir=$(lock_dir "$n")
    [[ "$held" == *":$n:"* ]] && continue
    if [ "$n" = build ] || [[ "$n" == sim-* ]]; then
      if [[ "$held" == *":release:"* ]]; then
        [ "$n" != build ] || [ "${BANANA_RELEASE_QUIET:-0}" = 1 ] || continue
      else
        rdir=$(lock_dir release)
        if [ -d "$rdir" ]; then
          rowner=$(cut -d' ' -f1 "$rdir/owner" 2>/dev/null)
          if [ -n "$rowner" ] && ancestor "$rowner"; then
            :
          elif stale "$rdir"; then
            rm -rf "$rdir"
          else
            blocked="the release ($(cat "$rdir/owner" 2>/dev/null))"
            break
          fi
        fi
      fi
    fi
    if mkdir "$dir" 2>/dev/null; then
      print -r -- "$$ $(date '+%H:%M') $*" > "$dir/owner"
      started $$ > "$dir/start"
      [ -n "${paths[$i]}" ] && print -r -- "${paths[$i]}" > "$dir/path"
      mine+=("$n")
      continue
    fi
    owner=$(cut -d' ' -f1 "$dir/owner" 2>/dev/null)
    if [ -n "$owner" ] && ancestor "$owner"; then held="$held$n:"; continue; fi
    if stale "$dir"; then rm -rf "$dir"; blocked=retry; break; fi
    if [[ "${2:-}" == *storage.py ]]; then
      blocked="$n"
    else
      blocked="$n ($(cat "$dir/owner" 2>/dev/null))"
    fi
    break
  done
  [ -z "$blocked" ] && break
  release
  [ "$blocked" = retry ] && continue
  if [ "$blocked" != "$said" ]; then print -u2 "xcode-lock: waiting for $blocked"; said=$blocked; fi
  sleep "${BANANA_LOCK_POLL:-5}"
done

for n in "${mine[@]}"; do held="$held$n:"; done
held=${held#:}; held=${held%:}; held=${held#:}
export BANANA_LOCKS_HELD="$held"

child=""
trap 'release; exit 130' INT
trap 'release; exit 143' TERM HUP
if (( ${mine[(I)build]} )) && [[ "${2:-}" != *storage.py && "${1:t}" != clean-builds.sh ]]; then
  storage_check || { release; exit 1; }
fi
"$@" <&0 &
child=$!
for n in "${mine[@]}"; do print -r -- "$child $(started $child)" > "$(lock_dir "$n")/child"; done
trap '[ -n "$child" ] && kill -TERM $child 2>/dev/null' INT TERM HUP
rc=0
while :; do
  wait $child; rc=$?
  kill -0 $child 2>/dev/null || break
done
release
exit $rc
