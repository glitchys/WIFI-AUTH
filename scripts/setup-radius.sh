#!/bin/bash
# Install the repo's FreeRADIUS configs and inject secrets from .env.
set -euo pipefail
cd "$(dirname "$0")/.."   # all paths below are repo-relative
: "${LDAP_BIND_PASSWORD:?set in .env}"
: "${TEST_SECRET:?set in .env}"
FR=/etc/freeradius/3.0

echo "[radius] installing configs"
install -o freerad -g freerad -m 640 radius/mods-available/ldap  "$FR/mods-available/ldap"
install -o freerad -g freerad -m 640 radius/mods-available/eap   "$FR/mods-available/eap"
install -o freerad -g freerad -m 640 radius/sites-available/default      "$FR/sites-available/default"
install -o freerad -g freerad -m 640 radius/sites-available/inner-tunnel "$FR/sites-available/inner-tunnel"
install -o freerad -g freerad -m 640 radius/clients.conf "$FR/clients.conf"
ln -sf ../mods-available/ldap "$FR/mods-enabled/ldap"

# Secrets live only in .env. Substitute the named placeholders - do NOT
# run envsubst over these files, it would eat FreeRADIUS's own ${certdir}.
echo "[radius] injecting secrets"
sed -i "s|\${LDAP_BIND_PASSWORD}|${LDAP_BIND_PASSWORD}|g" "$FR/mods-available/ldap"
sed -i "s|\${TEST_SECRET}|${TEST_SECRET}|g" "$FR/clients.conf"
sed -i "s|\${AP01_SECRET}|${AP01_SECRET:-CHANGE_ME_AP01}|g" "$FR/clients.conf"

echo "[radius] validating config"
freeradius -XC >/tmp/fr-check.log 2>&1 || { tail -20 /tmp/fr-check.log; exit 1; }
grep -q "Configuration appears to be OK" /tmp/fr-check.log \
    || { tail -20 /tmp/fr-check.log; exit 1; }
echo "[radius] config OK"
