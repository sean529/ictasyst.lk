#!/usr/bin/env bash
# Run once on a fresh Ubuntu LTS VM, as root.
# Installs Docker and locks the firewall down so only the allowed networks
# reach the site, and the ICT Asyst PSA hosts cannot reach this VM at all.
source "$(dirname "$0")/lib.sh"
load_env
[[ $EUID -eq 0 ]] || die "run as root"

if ! command -v docker >/dev/null; then
  curl -fsSL https://get.docker.com | sh
fi
apt-get update -qq
apt-get install -y -qq git ufw

ufw --force reset
ufw default deny incoming
ufw default allow outgoing

IFS=',' read -ra blocked <<<"${BLOCKED_HOSTS:-}"
for h in "${blocked[@]}"; do
  [[ -n "$h" ]] && ufw deny from "$h"
done
IFS=',' read -ra admins <<<"$ADMIN_CIDRS"
for c in "${admins[@]}"; do
  ufw allow from "$c" to any port 22 proto tcp
done
IFS=',' read -ra allowed <<<"$ALLOWED_CIDRS"
for c in "${allowed[@]}"; do
  ufw allow from "$c" to any port "$HTTP_PUBLISH_PORT" proto tcp
done
ufw --force enable
ufw status verbose

# Docker publishes ports through iptables and bypasses ufw's INPUT rules,
# so repeat the same policy in the DOCKER-USER chain.
iptables -F DOCKER-USER 2>/dev/null || iptables -N DOCKER-USER
iptables -A DOCKER-USER -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN
for h in "${blocked[@]}"; do
  [[ -n "$h" ]] && iptables -A DOCKER-USER -s "$h" -j DROP
done
for c in "${allowed[@]}"; do
  iptables -A DOCKER-USER -s "$c" -p tcp --dport "${NGINX_LISTEN_PORT:-8080}" -j RETURN
done
iptables -A DOCKER-USER -i lo -j RETURN
iptables -A DOCKER-USER -s 172.16.0.0/12 -j RETURN
iptables -A DOCKER-USER -m conntrack --ctstate NEW -p tcp --dport "${NGINX_LISTEN_PORT:-8080}" -j DROP
iptables -A DOCKER-USER -j RETURN
apt-get install -y -qq iptables-persistent
netfilter-persistent save

fetch_frappe_docker
echo "VM ready. Next: deploy/scripts/10-build-image.sh"
