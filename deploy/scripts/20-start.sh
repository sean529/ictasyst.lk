#!/usr/bin/env bash
# Renders the compose stack to deploy/generated/compose.yaml and starts it.
# Re-run after any change to the env file or a new image tag.
source "$(dirname "$0")/lib.sh"
load_env
fetch_frappe_docker

mkdir -p "$DEPLOY_DIR/generated"
# shellcheck disable=SC2046
docker compose --project-name "$PROJECT" --env-file "$ENV_FILE" $(compose_files) \
  config > "$DEPLOY_DIR/generated/compose.yaml"
docker compose --project-name "$PROJECT" -f "$DEPLOY_DIR/generated/compose.yaml" up -d
docker compose --project-name "$PROJECT" -f "$DEPLOY_DIR/generated/compose.yaml" ps
