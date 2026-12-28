#!/usr/bin/env bash
# Writes lab/.env with random secrets. Run once, from the lab directory.
#   LAB_HOST=192.0.2.10 TRUSTED_PROXY=192.0.2.50/32 ./init-env.sh
set -euo pipefail
cd "$(dirname "$0")"
[ -e .env ] && { echo ".env exists, not overwriting"; exit 1; }

: "${LAB_HOST:?set LAB_HOST to the Docker host IP or name your browser uses}"
: "${TRUSTED_PROXY:?set TRUSTED_PROXY to the IP/CIDR allowed to send X-Forwarded-For (your reverse proxy, or your own PC in the lab)}"

rnd() { head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c "${1:-24}"; }
# AD passwords must meet complexity rules
adpw() { echo "Aa1!$(rnd 20)"; }

umask 077
cat > .env <<EOF
LAB_HOST=${LAB_HOST}
TRUSTED_PROXY=${TRUSTED_PROXY}
KC_PORT=${KC_PORT:-8180}
OIDC_APP_PORT=${OIDC_APP_PORT:-8181}
SAML_APP_PORT=${SAML_APP_PORT:-8182}
DNS_FORWARDER=${DNS_FORWARDER:-1.1.1.1}
KC_ADMIN_PASSWORD=$(rnd)
OIDC_CLIENT_SECRET=$(rnd 32)
OAUTH2_COOKIE_SECRET=$(rnd 32)
SAMBA_ADMIN_PASS=$(adpw)
LDAP_BIND_PASS=$(adpw)
EOF
echo "wrote $(pwd)/.env (mode 600)"
