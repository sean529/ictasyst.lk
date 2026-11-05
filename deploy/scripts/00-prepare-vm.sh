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
# iptables-persistent removes ufw on Ubuntu, so the firewall is plain iptables only.
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq git iptables-persistent
command -v ufw >/dev/null && { ufw --force disable || true; }

IFS=',' read -ra blocked <<<"${BLOCKED_HOSTS:-}"
IFS=',' read -ra admins <<<"$ADMIN_CIDRS"
IFS=',' read -ra allowed <<<"$ALLOWED_CIDRS"

# Host ports (SSH): chain LK-INPUT, hooked first in INPUT.
iptables -N LK-INPUT 2>/dev/null || iptables -F LK-INPUT
iptables -C INPUT -j LK-INPUT 2>/dev/null || iptables -I INPUT 1 -j LK-INPUT
iptables -A LK-INPUT -i lo -j RETURN
iptables -A LK-INPUT -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN
for h in "${blocked[@]}"; do
  [[ -n "$h" ]] && iptables -A LK-INPUT -s "$h" -j DROP
done
iptables -A LK-INPUT -p icmp -j RETURN
for c in "${admins[@]}"; do
  [[ -n "$c" ]] && iptables -A LK-INPUT -s "$c" -p tcp --dport 22 -j RETURN
done
iptables -A LK-INPUT -i docker0 -j RETURN
iptables -A LK-INPUT -i br-+ -j RETURN
iptables -A LK-INPUT -j DROP

# Published container ports bypass INPUT, so repeat the policy in DOCKER-USER.
# Docker matches the container port here (after DNAT), not the published one.
iptables -N DOCKER-USER 2>/dev/null || iptables -F DOCKER-USER
iptables -A DOCKER-USER -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN
for h in "${blocked[@]}"; do
  [[ -n "$h" ]] && iptables -A DOCKER-USER -s "$h" -j DROP
done
iptables -A DOCKER-USER -i docker0 -j RETURN
iptables -A DOCKER-USER -i br-+ -j RETURN
for c in "${allowed[@]}" "${admins[@]}"; do
  [[ -n "$c" ]] && iptables -A DOCKER-USER -s "$c" -p tcp --dport "${NGINX_LISTEN_PORT:-8080}" -j RETURN
done
iptables -A DOCKER-USER -m conntrack --ctstate NEW -j DROP
iptables -A DOCKER-USER -j RETURN

netfilter-persistent save
iptables -S LK-INPUT
iptables -S DOCKER-USER

fetch_frappe_docker
echo "VM ready. Next: deploy/scripts/10-build-image.sh"
