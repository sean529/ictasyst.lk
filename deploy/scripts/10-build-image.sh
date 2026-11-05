#!/usr/bin/env bash
# Builds one image holding Frappe, ERPNext, Frappe HR and the Sri Lanka
# localisation app (from deploy/apps.json, with frappe_docker's layered image),
# then adds this repo's ictasyst_lk payroll app on top.
source "$(dirname "$0")/lib.sh"
load_env
fetch_frappe_docker

docker build \
  --build-arg=FRAPPE_PATH=https://github.com/frappe/frappe \
  --build-arg=FRAPPE_BRANCH="$FRAPPE_BRANCH" \
  --secret=id=apps_json,src="$DEPLOY_DIR/apps.json" \
  --tag="$CUSTOM_IMAGE:$CUSTOM_TAG-base" \
  --file="$FRAPPE_DOCKER_DIR/images/layered/Containerfile" \
  "$FRAPPE_DOCKER_DIR"

docker build \
  --build-arg=BASE_IMAGE="$CUSTOM_IMAGE:$CUSTOM_TAG-base" \
  --tag="$CUSTOM_IMAGE:$CUSTOM_TAG" \
  --file="$DEPLOY_DIR/Containerfile" \
  "$DEPLOY_DIR/.."

echo "Built $CUSTOM_IMAGE:$CUSTOM_TAG. Next: deploy/scripts/20-start.sh"
