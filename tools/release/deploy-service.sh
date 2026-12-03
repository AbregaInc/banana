#!/bin/bash
# Deploy the Banana service (Service/) to Beta or production, from a pushed, clean commit.
#
#   tools/release/deploy-service.sh beta
#   tools/release/deploy-service.sh prod --yes-prod
#   tools/release/deploy-service.sh beta --dry-run      # the checks that touch nothing, and the plan
#
# Steps:
#   1. clean tree, HEAD pushed, and the commit's public source archive downloadable (the service
#      links to it: Service/README.md, "Versioned source offer");
#   2. npm test;
#   3. the pending D1 migrations, each checked additive (tools/release/migration-additive.py), then
#      applied: before the Worker, which may read their columns (--defer-migration FILE skips a
#      reviewed post-deploy destructive migration until after the Worker is live);
#   4. wrangler deploy with SOURCE_REVISION and SOURCE_ARCHIVE_URL for this commit;
#   5. smoke test: /v1/health, /v2/sync answers signed_out, /v1/source names this commit.
# The rules (tools/release/deploy_guard.py, docs/release/RELEASE-PROCESS.md):
#   * every deploy contains the live revision, or it drops what the service serves
#     (--replace-baseline is the deliberate exception);
#   * `prod` deploys a commit that is on origin/main (--hotfix: broken production only, a commit
#     that contains the live revision, merged into main straight after);
#   * `prod` needs --yes-prod AND the owner's recorded approval for this commit:
#       python3 tools/release/approval.py approve deploy prod --quote "<their words>"
#   * one deploy per target at a time (tools/agents/xcode-lock.sh), and each one is recorded:
#       python3 tools/release/deploy_log.py recent
# A dry run checks the migrations changed since the last release tag instead of asking D1 which
# are pending, and takes no lock and records nothing.
set -uo pipefail
cd "$(dirname "$0")/../.."
. tools/release/lib.sh
. tools/release/live-baseline.sh

all_args=("$@")
target=${1:-}; shift || true
yes_prod=0
replace_baseline=0
hotfix=0
defer_migrations=()
while [ $# -gt 0 ]; do
  case "$1" in
    --yes-prod) yes_prod=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --replace-baseline) replace_baseline=1; shift ;;
    --hotfix) hotfix=1; shift ;;
    --defer-migration)
      [ $# -ge 2 ] || die "--defer-migration requires a migration filename"
      [[ "$2" =~ ^[0-9]{4}_[A-Za-z0-9_]+\.sql$ ]] || die "invalid --defer-migration filename: $2"
      [ -f "Service/migrations/$2" ] || die "unknown --defer-migration file: Service/migrations/$2"
      defer_migrations+=("$2"); shift 2 ;;
    *) die "unknown option $1" ;;
  esac
done
case "$target" in
  beta) env_args=(--env beta); db=banana-service-beta; host=https://beta-api.bananatheapp.com ;;
  prod) env_args=(--env=""); db=banana-service; host=https://api.bananatheapp.com
        [ "$yes_prod" = 1 ] || die "production deploys need --yes-prod" ;;
  *) sed -n '2,21p' "$0"; exit 2 ;;
esac
# One deploy per target at a time: a second one waits, then sees what the first put live.
if [ "$DRY_RUN" != 1 ] && [ -z "${BANANA_DEPLOY_LOCKED:-}" ]; then
  export BANANA_DEPLOY_LOCKED=1
  exec tools/agents/xcode-lock.sh -l "deploy-$target" "$0" "${all_args[@]}"
fi
WRANGLER=(npx --yes "wrangler@${WRANGLER_VERSION:-4.158.0}")
rev=$(git rev-parse HEAD)
branch=$(git rev-parse --abbrev-ref HEAD)
deploy_recorded=0
finish_deploy() {
  local rc=$?
  if [ "$deploy_recorded" = 1 ]; then
    python3 tools/release/deploy_log.py record "$target" "$rev" "$([ "$rc" = 0 ] && echo ok || echo failed)" --branch "$branch" || true
  fi
  summary
}
archive="https://github.com/$REPO_SLUG/archive/$rev.tar.gz"
if [ "$DRY_RUN" = 1 ]; then OUT=$(mktemp -d "${TMPDIR:-/tmp}/deploy-service-$target.XXXXXX"); else OUT=private/releases/service-$target-$(date +%Y%m%d-%H%M%S); fi
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd -P)
trap 'finish_deploy' EXIT
say "Deploy service to $target ($host) from ${rev:0:12} on $branch$([ "$DRY_RUN" = 1 ] && echo ', dry run')"
say "Recent deploys (python3 tools/release/deploy_log.py recent):"
python3 tools/release/deploy_log.py recent 3

step source
if [ "$DRY_RUN" = 1 ]; then
  require_clean_tree || say "  (a real deploy refuses this tree)"
else
  require_clean_tree || die "commit first: the deployed revision must be a public commit"
  git fetch origin --quiet
  git branch -r --contains "$rev" | grep -q . || die "push ${rev:0:12} first: the source offer must be downloadable"
  curl -fsIL -o /dev/null "$archive" || die "the source archive is not downloadable: $archive"
fi
live=$(live_revision "$host")
guard_flags=()
[ "$hotfix" = 1 ] && guard_flags+=(--hotfix)
[ "$replace_baseline" = 1 ] && guard_flags+=(--replace-baseline)
if why=$(python3 tools/release/deploy_guard.py check "$target" --head "$rev" --live "$live" --main origin/main ${guard_flags[@]+"${guard_flags[@]}"}); then
  [ -n "$why" ] && say "  $why"
  [ "$replace_baseline" = 1 ] || say "  contains the live revision ${live:0:12}"
elif [ "$DRY_RUN" = 1 ]; then
  say "  (a real deploy refuses this commit: $why)"
else
  die "$why"
fi
if [ "$target" = prod ] && [ "$DRY_RUN" != 1 ]; then
  # The owner's word, for this commit, recorded (tools/release/approval.py): before any work is done.
  python3 tools/release/approval.py require deploy prod --bind-revision || exit 3
fi
if [ "$DRY_RUN" != 1 ]; then
  python3 tools/release/deploy_log.py record "$target" "$rev" started --branch "$branch" || true
  deploy_recorded=1
fi
say "  SOURCE_ARCHIVE_URL=$archive"
step_done

step tests
# npm runs inside Service/ so a version manager (Volta) picks the Node it pins there.
(cd Service && run npm ci --no-audit --no-fund) || die "npm ci failed"
(cd Service && run npm test) || die "service tests failed"
step_done

step migrations
if [ "$DRY_RUN" = 1 ]; then
  tag=$(last_release_tag)
  pending=$(git diff --name-only --diff-filter=A "${tag:-HEAD}" HEAD -- Service/migrations/ | sed 's|^Service/migrations/||')
  say "  added since ${tag:-?}: ${pending:-none} (a real deploy asks D1 which are pending)"
else
  (cd Service && "${WRANGLER[@]}" d1 migrations list "$db" --remote "${env_args[@]}") > "$OUT/migrations-list.txt" 2>&1 ||
    { cat "$OUT/migrations-list.txt"; die "could not list pending migrations"; }
  pending=$(grep -oE '[0-9]{4}_[A-Za-z0-9_]+\.sql' "$OUT/migrations-list.txt" | sort -u)
  say "  pending: ${pending:-none}"
fi
is_deferred_migration() {
  local candidate=$1 d
  for d in ${defer_migrations[@]+"${defer_migrations[@]}"}; do
    [ "$d" = "$candidate" ] && return 0
  done
  return 1
}
if [ -n "$pending" ]; then
  apply_pending=() deferred_pending=()
  for f in $pending; do
    if is_deferred_migration "$f"; then deferred_pending+=("$f")
    else apply_pending+=("$f"); fi
  done
  if [ ${#deferred_pending[@]} -gt 0 ]; then
    say "  deferred post-deploy migrations: ${deferred_pending[*]}"
  fi
  if [ ${#apply_pending[@]} -gt 0 ]; then
    if [ ${#deferred_pending[@]} -gt 0 ] && [ "$DRY_RUN" != 1 ]; then
      die "cannot run wrangler d1 migrations apply while deferred migrations remain pending (${deferred_pending[*]}): apply pre-deploy migrations (${apply_pending[*]}) first so only deferred migrations remain pending, then rerun"
    fi
    files=(); for f in "${apply_pending[@]}"; do files+=("Service/migrations/$f"); done
    python3 tools/release/migration-additive.py "${files[@]}" || die "a pending migration is not additive: apply it as its own reviewed step"
    (cd Service && run "${WRANGLER[@]}" d1 migrations apply "$db" --remote "${env_args[@]}") || die "migrations failed"
  elif [ ${#deferred_pending[@]} -gt 0 ]; then
    say "  skipping pre-deploy migrations apply; apply deferred migration(s) after smoke test: ${deferred_pending[*]}"
  fi
fi
step_done

step deploy
(cd Service && run "${WRANGLER[@]}" deploy "${env_args[@]}" --var "SOURCE_REVISION:$rev" --var "SOURCE_ARCHIVE_URL:$archive") ||
  die "deploy failed"
step_done

step smoke
if [ "$DRY_RUN" = 1 ]; then
  say "  would check $host/v1/health, POST $host/v2/sync (401 signed_out), $host/v1/source (revision ${rev:0:12})"
else
  [ "$(curl -fsS "$host/v1/health")" = ok ] || die "health check failed"
  code=$(curl -s -o "$OUT/sync.json" -w '%{http_code}' -X POST "$host/v2/sync" -H 'content-type: application/json' -d '{}')
  [ "$code" = 401 ] || die "/v2/sync answered $code, not 401"
  curl -fsS "$host/v1/source" | python3 -c 'import json,sys; d=json.load(sys.stdin); r=sys.argv[1]; sys.exit(0 if r in json.dumps(d) else "the source offer names another revision")' "$rev" ||
    die "/v1/source does not name ${rev:0:12}"
  say "  health ok, sync 401, source ${rev:0:12}"
fi
step_done
if [ "$DRY_RUN" = 1 ]; then say "Dry run complete: nothing was deployed."; else
  [ "$target" != prod ] || python3 tools/release/approval.py consume deploy prod
  say "Service $target is at ${rev:0:12}."
fi
