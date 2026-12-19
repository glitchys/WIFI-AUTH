#!/bin/bash
# Provision OpenLDAP: domain, DIT, users, groups, ACLs.
set -euo pipefail
cd "$(dirname "$0")/.."   # all paths below are repo-relative
: "${LDAP_ADMIN_PASSWORD:?set in .env}"
: "${LDAP_BIND_PASSWORD:?set in .env}"
BASE="dc=campus,dc=local"

echo "[ldap] configuring slapd for campus.local"
cat > /tmp/slapd.debconf <<DEB
slapd slapd/no_configuration boolean false
slapd slapd/domain string campus.local
slapd shared/organization string Campus Wireless
slapd slapd/password1 password ${LDAP_ADMIN_PASSWORD}
slapd slapd/password2 password ${LDAP_ADMIN_PASSWORD}
slapd slapd/purge_database boolean true
slapd slapd/move_old_database boolean true
slapd slapd/backend select MDB
slapd slapd/allow_ldap_v2 boolean false
DEB
debconf-set-selections /tmp/slapd.debconf
rm -rf /var/lib/ldap/* /etc/ldap/slapd.d/*
dpkg-reconfigure -f noninteractive slapd >/dev/null 2>&1 || true

echo "[ldap] starting slapd"
# dpkg-reconfigure restarts slapd wherever an init system will let it -
# true under systemd (a VM), false in a container where policy-rc.d
# blocks it. Any instance left running makes our own slapd fail to bind,
# and set -e then kills this script with no message at all. Stop them.
systemctl stop slapd 2>/dev/null || true
pkill -x slapd 2>/dev/null || true
sleep 1

mkdir -p /var/run/slapd && chown openldap:openldap /var/run/slapd
/usr/sbin/slapd -h "ldap:/// ldapi:///" -u openldap -g openldap \
    || { echo "[ldap] FATAL: slapd would not start"; exit 1; }

up=0
for i in $(seq 1 30); do
    if ldapwhoami -x -D "cn=admin,$BASE" -w "$LDAP_ADMIN_PASSWORD" \
         -H ldap://localhost >/dev/null 2>&1; then up=1; break; fi
    sleep 0.5
done
[ "$up" = 1 ] || { echo "[ldap] FATAL: slapd did not answer on localhost:389"; exit 1; }

echo "[ldap] loading DIT"
ldapadd -x -D "cn=admin,$BASE" -w "$LDAP_ADMIN_PASSWORD" -H ldap://localhost -f ldap/01-structure.ldif >/dev/null

echo "[ldap] generating salted {SSHA} credentials"
./scripts/gen-users.sh ldap/02-users.ldif >/dev/null
ldapadd -x -D "cn=admin,$BASE" -w "$LDAP_ADMIN_PASSWORD" -H ldap://localhost -f ldap/02-users.ldif >/dev/null
ldapadd -x -D "cn=admin,$BASE" -w "$LDAP_ADMIN_PASSWORD" -H ldap://localhost -f ldap/03-groups.ldif >/dev/null

echo "[ldap] applying ACLs (radbind must NOT be able to read userPassword)"
ldapmodify -Y EXTERNAL -H ldapi:/// -f ldap/04-acl.ldif >/dev/null 2>&1

echo "[ldap] ready"
