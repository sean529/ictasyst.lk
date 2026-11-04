#!/usr/bin/env bash
# Shared helpers for the deploy scripts.
set -euo pipefail

DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ENV_FILE:-$DEPLOY_DIR/ictasyst-lk.env}"
FRAPPE_DOCKER_DIR="${FRAPPE_DOCKER_DIR:-/opt/frappe_docker}"
PROJECT=ictasyst-lk

die() { echo "error: $*" >&2; exit 1; }

load_env() {
  [[ -f "$ENV_FILE" ]] || die "missing $ENV_FILE (copy ictasyst-lk.env.example and fill it in)"
  set -a
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  set +a
  if grep -q 'change-me' "$ENV_FILE"; then
    die "replace every change-me value in $ENV_FILE first"
  fi
}

fetch_frappe_docker() {
  if [[ ! -d "$FRAPPE_DOCKER_DIR/.git" ]]; then
    git clone https://github.com/frappe/frappe_docker "$FRAPPE_DOCKER_DIR"
  fi
  git -C "$FRAPPE_DOCKER_DIR" fetch --quiet origin
  git -C "$FRAPPE_DOCKER_DIR" checkout --quiet "$FRAPPE_DOCKER_REF"
}

# The compose files used for this single-server stack:
# MariaDB and Redis inside the stack, nginx published on the LAN, scheduled backups.
compose_files() {
  local d="$FRAPPE_DOCKER_DIR"
  echo "-f $d/compose.yaml -f $d/overrides/compose.mariadb.yaml -f $d/overrides/compose.redis.yaml -f $d/overrides/compose.noproxy.yaml -f $d/overrides/compose.backup-cron.yaml"
}
