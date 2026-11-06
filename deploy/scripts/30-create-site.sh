#!/usr/bin/env bash
# Creates the ERPNext site and installs Frappe HR, the Sri Lanka localisation
# app and the ictasyst_lk payroll app.
# Safe to run once; it stops if the site already exists.
source "$(dirname "$0")/lib.sh"
load_env
dc() { docker compose --project-name "$PROJECT" -f "$DEPLOY_DIR/generated/compose.yaml" "$@"; }

if dc exec -T backend test -d "sites/$SITE_NAME"; then
  die "site $SITE_NAME already exists"
fi

dc exec -T backend bench new-site "$SITE_NAME" \
  --mariadb-user-host-login-scope=% \
  --db-root-password "$DB_PASSWORD" \
  --admin-password "$ADMIN_PASSWORD" \
  --install-app erpnext \
  --install-app hrms \
  --install-app erpnext_srilankan_localisation \
  --install-app ictasyst_lk
dc exec -T backend bench use "$SITE_NAME"
dc exec -T backend bench --site "$SITE_NAME" set-config default_currency LKR
# Brevo SMTP relay drops the login if the client sends EHLO again after AUTH.
dc exec -T backend bench --site "$SITE_NAME" set-config -p smtp_no_ehlo_after_auth 1

echo "Site ready at http://<vm-address>:$HTTP_PUBLISH_PORT (log in as Administrator)."
echo "Run the setup wizard: country Sri Lanka, currency LKR, fiscal year 1 Apr to 31 Mar."
