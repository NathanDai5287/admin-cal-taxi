#!/usr/bin/env bash
# Builds a commit in its own folder, checks it on a spare port, then makes it live.
#
#   deploy.sh          deploy origin/main if it is new (what the timer runs)
#   deploy.sh <ref>    deploy this branch, tag, or commit, even if it failed before
#
# A failed build or health check leaves the running version alone.
set -euo pipefail

APP_DIR="${APP_DIR:-$HOME/apps/admin-cal-taxi}"
SERVICE="${SERVICE:-admin-cal-taxi-web.service}"
LIVE_PORT="${LIVE_PORT:-3010}"
CHECK_PORT="${CHECK_PORT:-3011}"
RELEASES_TO_KEEP=3
HEALTH_ATTEMPTS=30

REPO="$APP_DIR/repo"
RELEASES="$APP_DIR/releases"
CURRENT="$APP_DIR/current"
ENV_FILE="$APP_DIR/shared/production.env"
FAILED_FILE="$APP_DIR/shared/last-failed-commit"
requested_ref="${1:-}"
check_pid=""

log() { echo "[deploy] $*"; }

stop_check_server() {
  [[ -n "$check_pid" ]] || return 0
  kill "$check_pid" 2>/dev/null || true
  wait "$check_pid" 2>/dev/null || true
  check_pid=""
}

page_ok() {
  curl --silent --fail --max-time 10 --output /dev/null \
    --header "Host: $2" --header "X-Forwarded-Proto: https" "http://127.0.0.1:$1$3"
}

healthy() {
  local port="$1" attempt
  for ((attempt = 0; attempt < HEALTH_ATTEMPTS; attempt++)); do
    if page_ok "$port" cal.taxi / \
      && page_ok "$port" admin.cal.taxi /reimbursements/login \
      && page_ok "$port" reimbursements.cal.taxi /login; then
      return 0
    fi
    sleep 1
  done
  return 1
}

activate() {
  ln -sfn "$1" "$CURRENT.next"
  mv -T "$CURRENT.next" "$CURRENT"
  systemctl --user restart "$SERVICE"
}

# Callers use "build_release || fail", which switches off "set -e" in here, so
# every step has to pass its own failure on.
build_release() {
  local release="$1" commit="$2"
  rm -rf "$release"
  mkdir -p "$release" || return 1
  git -C "$REPO" archive "$commit" | tar -x -C "$release" || return 1
  # The commit doubles as Next's deployment ID, so tabs left open on an older
  # version reload instead of calling code that no longer exists.
  echo "NEXT_DEPLOYMENT_ID=$commit" > "$release/release.env"
  (
    cd "$release" || exit 1
    npm ci --no-audit --no-fund || exit 1
    set -a
    # shellcheck disable=SC1090,SC1091
    source "$ENV_FILE"
    # shellcheck disable=SC1091
    source release.env
    set +a
    npm run build
  )
}

check_release() {
  local release="$1"
  if (exec 3<>"/dev/tcp/127.0.0.1/$CHECK_PORT") 2>/dev/null; then
    log "Port $CHECK_PORT is already in use, so the new version cannot be checked."
    return 1
  fi
  (
    cd "$release" || exit 1
    set -a
    # shellcheck disable=SC1090,SC1091
    source "$ENV_FILE"
    # shellcheck disable=SC1091
    source release.env
    set +a
    exec node node_modules/next/dist/bin/next start -H 127.0.0.1 -p "$CHECK_PORT"
  ) &
  check_pid=$!
  local result=0
  healthy "$CHECK_PORT" || result=1
  stop_check_server
  return "$result"
}

prune_releases() {
  local live old
  live="$(readlink -f "$CURRENT")"
  find "$RELEASES" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\n' \
    | sort -rn | cut -d' ' -f2- | tail -n "+$((RELEASES_TO_KEEP + 1))" \
    | while read -r old; do
        [[ "$old" == "$live" ]] || rm -rf "$old"
      done
}

fail() {
  echo "$commit" > "$FAILED_FILE"
  log "$1"
  exit 1
}

trap stop_check_server EXIT
mkdir -p "$RELEASES"
exec 9> "$APP_DIR/shared/deploy.lock"
if ! flock -n 9; then
  log "Another deployment is running."
  exit 0
fi

git -C "$REPO" fetch --quiet --prune origin
if [[ -z "$requested_ref" ]]; then
  commit="$(git -C "$REPO" rev-parse origin/main)"
else
  commit="$(git -C "$REPO" rev-parse --verify --quiet "origin/$requested_ref^{commit}" \
    || git -C "$REPO" rev-parse --verify "$requested_ref^{commit}")"
fi

previous="$(readlink -f "$CURRENT" 2>/dev/null || true)"
release="$RELEASES/$commit"
if [[ "$previous" == "$release" && -z "$requested_ref" ]]; then exit 0; fi
if [[ -z "$requested_ref" && "$(cat "$FAILED_FILE" 2>/dev/null)" == "$commit" ]]; then exit 0; fi

if [[ "$previous" == "$release" ]]; then
  log "$commit is already live. Restarting it."
  systemctl --user restart "$SERVICE"
  healthy "$LIVE_PORT" || { log "The live site is not healthy."; exit 1; }
  exit 0
fi

if [[ -f "$release/.verified" ]]; then
  log "Reusing the finished build of $commit"
else
  log "Building $commit"
  build_release "$release" "$commit" || fail "Build failed. The live version is unchanged."
  check_release "$release" || fail "Health check failed. The live version is unchanged."
  touch "$release/.verified"
fi

activate "$release"
if ! healthy "$LIVE_PORT"; then
  if [[ -d "$previous" ]]; then
    activate "$previous"
    fail "$commit did not start. Went back to $(basename "$previous")."
  fi
  fail "$commit did not start, and there is no earlier version to go back to."
fi

rm -f "$FAILED_FILE"
touch "$release"
prune_releases
log "Live: $commit"
