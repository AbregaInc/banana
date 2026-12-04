#!/usr/bin/env bash
# Regenerate published content, run all static checks, and deploy bananatheapp.com from clean main.
#
#   LandingPage/publish.sh [--dry-run]
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$ROOT"

dry_run=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=1; shift ;;
    -h|--help) sed -n '2,4p' "$0"; exit 0 ;;
    *) printf 'FAILED: unknown option: %s\n' "$1" >&2; exit 2 ;;
  esac
done

dirty=$(git status --porcelain --untracked-files=normal)
if [ -n "$dirty" ]; then
  printf 'FAILED: working tree is not clean; commit or stash changes before publishing:\n%s\n' "$dirty" >&2
  exit 1
fi

# What is deployed is exactly origin/main, from `main` or from origin/main checked out detached
# (how a release worktree builds a tag; local `main` may be checked out elsewhere). Never a feature branch.
branch=$(git symbolic-ref -q --short HEAD || true)
if [ -n "$branch" ] && [ "$branch" != main ]; then
  printf 'FAILED: publish.sh deploys from main or a detached origin/main, not from branch %s.\n' "$branch" >&2
  exit 1
fi
git fetch -q origin main
rev=$(git rev-parse HEAD)
origin_main=$(git rev-parse origin/main)
if [ "$rev" != "$origin_main" ]; then
  printf 'FAILED: HEAD (%s) does not match origin/main (%s); merge to main and pull, or push HEAD to main, first.\n' "${rev:0:8}" "${origin_main:0:8}" >&2
  exit 1
fi
branch=main

uv run --locked LandingPage/build_content.py
python3 LandingPage/check_site.py
python3 LandingPage/mac_release.py LandingPage/site --hosted

if ! git diff --quiet -- LandingPage/site; then
  printf 'FAILED: build_content.py changed generated files under LandingPage/site; commit those outputs on main first.\n' >&2
  git status --short -- LandingPage/site >&2
  exit 1
fi

if [ "$dry_run" = 1 ]; then
  echo "Dry run complete: clean main (${rev:0:8}) validated; nothing deployed."
  exit 0
fi

deploy_recorded=0
finish_deploy() {
  local rc=$?
  if [ "$deploy_recorded" = 1 ]; then
    python3 "$ROOT/tools/release/deploy_log.py" record site "$rev" "$([ "$rc" = 0 ] && echo ok || echo failed)" --branch "$branch" || true
  fi
}
trap 'finish_deploy' EXIT

python3 "$ROOT/tools/release/deploy_log.py" record site "$rev" started --branch "$branch" || true
deploy_recorded=1

(
  cd "$ROOT/LandingPage"
  volta run --node 24.22.1 --bundled-npm npx --yes wrangler@4.81.1 deploy
)
